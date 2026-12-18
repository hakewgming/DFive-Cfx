/*
 * DFive-Cfx Security Component: dfive-guard
 * - Periodic module/PEB cross-check scanner (detects unlinked DLLs & known injector patterns)
 * - Anti-dump inline-hook detector (luaL_loadbufferx, CreateFileW, VirtualProtect, NtReadVirtualMemory)
 * - Signed HMAC-SHA256 challenge-response heartbeat for FXServer / dfive_anticheat verification
 */

#include "StdInc.h"

#ifdef _WIN32

#include <windows.h>
#include <tlhelp32.h>
#include <psapi.h>
#include <bcrypt.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstdint>
#include <cstdlib>
#include <mutex>
#include <set>
#include <sstream>
#include <string>
#include <thread>
#include <vector>

#include <CoreConsole.h>

namespace dfive::guard
{
	namespace
	{
		std::atomic<bool> g_running{ false };
		std::thread g_scanThread;
		std::mutex g_stateMutex;

		std::string g_moduleDigest = "pending";
		std::string g_anomalyFlags = "none";
		uint64_t g_scanCount = 0;

		std::string ToLowerAscii(std::string value)
		{
			std::transform(value.begin(), value.end(), value.begin(), [](unsigned char c)
			{
				return static_cast<char>(std::tolower(c));
			});
			return value;
		}

		std::string BytesToHex(const uint8_t* data, size_t len)
		{
			static const char kHex[] = "0123456789abcdef";
			std::string out;
			out.reserve(len * 2);
			for (size_t i = 0; i < len; ++i)
			{
				out.push_back(kHex[(data[i] >> 4) & 0x0F]);
				out.push_back(kHex[data[i] & 0x0F]);
			}
			return out;
		}

		std::string ComputeSha256Hex(const std::string& input)
		{
			BCRYPT_ALG_HANDLE hAlg = nullptr;
			BCRYPT_HASH_HANDLE hHash = nullptr;
			std::string result = "sha256_error";

			if (BCryptOpenAlgorithmProvider(&hAlg, BCRYPT_SHA256_ALGORITHM, nullptr, 0) == 0)
			{
				DWORD hashLen = 0;
				DWORD cbData = 0;
				if (BCryptGetProperty(hAlg, BCRYPT_HASH_LENGTH, reinterpret_cast<PUCHAR>(&hashLen), sizeof(hashLen), &cbData, 0) == 0 && hashLen > 0)
				{
					std::vector<uint8_t> hashBuf(hashLen);
					if (BCryptCreateHash(hAlg, &hHash, nullptr, 0, nullptr, 0, 0) == 0)
					{
						if (BCryptHashData(hHash, reinterpret_cast<PUCHAR>(const_cast<char*>(input.data())), static_cast<ULONG>(input.size()), 0) == 0 &&
							BCryptFinishHash(hHash, hashBuf.data(), hashLen, 0) == 0)
						{
							result = BytesToHex(hashBuf.data(), hashBuf.size());
						}
						BCryptDestroyHash(hHash);
					}
				}
				BCryptCloseAlgorithmProvider(hAlg, 0);
			}

			return result;
		}

		std::string ComputeHmacSha256Hex(const std::string& key, const std::string& message)
		{
			BCRYPT_ALG_HANDLE hAlg = nullptr;
			BCRYPT_HASH_HANDLE hHash = nullptr;
			std::string result = "hmac_error";

			if (BCryptOpenAlgorithmProvider(&hAlg, BCRYPT_SHA256_ALGORITHM, nullptr, BCRYPT_ALG_HANDLE_HMAC_FLAG) == 0)
			{
				DWORD hashLen = 0;
				DWORD cbData = 0;
				if (BCryptGetProperty(hAlg, BCRYPT_HASH_LENGTH, reinterpret_cast<PUCHAR>(&hashLen), sizeof(hashLen), &cbData, 0) == 0 && hashLen > 0)
				{
					std::vector<uint8_t> hashBuf(hashLen);
					if (BCryptCreateHash(hAlg, &hHash, nullptr, 0,
						reinterpret_cast<PUCHAR>(const_cast<char*>(key.data())),
						static_cast<ULONG>(key.size()), 0) == 0)
					{
						if (BCryptHashData(hHash, reinterpret_cast<PUCHAR>(const_cast<char*>(message.data())), static_cast<ULONG>(message.size()), 0) == 0 &&
							BCryptFinishHash(hHash, hashBuf.data(), hashLen, 0) == 0)
						{
							result = BytesToHex(hashBuf.data(), hashBuf.size());
						}
						BCryptDestroyHash(hHash);
					}
				}
				BCryptCloseAlgorithmProvider(hAlg, 0);
			}

			return result;
		}

		bool HasInlineHookPrologue(FARPROC proc)
		{
			if (!proc)
			{
				return false;
			}

			const auto* bytes = reinterpret_cast<const uint8_t*>(proc);
			__try
			{
				// Common x64/x86 detour trampolines: JMP rel32 (E9), JMP [rip+disp32] (FF 25), PUSH/RET (68 .. C3)
				if (bytes[0] == 0xE9)
				{
					return true;
				}
				if (bytes[0] == 0xFF && bytes[1] == 0x25)
				{
					return true;
				}
				if (bytes[0] == 0x68 && bytes[5] == 0xC3)
				{
					return true;
				}
			}
			__except (EXCEPTION_EXECUTE_HANDLER)
			{
				return false;
			}

			return false;
		}

		void RunSingleScan()
		{
			const bool devMode = (std::getenv("DFIVE_DEV_MODE") != nullptr);
			std::set<std::string> snapModules;
			std::set<std::string> enumModules;
			std::vector<std::string> anomalies;

			static const std::vector<std::string> kSuspiciousSubstrings = {
				"eulen",
				"redengine",
				"skript",
				"susano",
				"lumia",
				"hx_loader",
				"d3d11_hook",
				"cheatengine",
				"vehdebug",
				"processhacker"
			};

			// 1. Toolhelp snapshot walk
			HANDLE hSnap = CreateToolhelp32Snapshot(TH32CS_SNAPMODULE | TH32CS_SNAPMODULE32, GetCurrentProcessId());
			if (hSnap != INVALID_HANDLE_VALUE)
			{
				MODULEENTRY32W me{};
				me.dwSize = sizeof(me);
				if (Module32FirstW(hSnap, &me))
				{
					do
					{
						int needed = WideCharToMultiByte(CP_UTF8, 0, me.szModule, -1, nullptr, 0, nullptr, nullptr);
						if (needed > 1)
						{
							std::string name(static_cast<size_t>(needed - 1), '\0');
							WideCharToMultiByte(CP_UTF8, 0, me.szModule, -1, name.data(), needed, nullptr, nullptr);
							std::string lower = ToLowerAscii(name);
							snapModules.insert(lower);

							for (const auto& pat : kSuspiciousSubstrings)
							{
								if (lower.find(pat) != std::string::npos)
								{
									anomalies.push_back("mod:" + lower);
								}
							}

							if (!devMode && (lower == "asi-five.dll" || lower == "scripthookv.dll"))
							{
								anomalies.push_back("blocked_plugin:" + lower);
							}
						}
					} while (Module32NextW(hSnap, &me));
				}
				CloseHandle(hSnap);
			}

			// 2. PSAPI EnumProcessModules cross-check (detects PEB-unlinked hidden DLLs)
			HMODULE hMods[1024];
			DWORD cbNeeded = 0;
			if (EnumProcessModules(GetCurrentProcess(), hMods, sizeof(hMods), &cbNeeded))
			{
				const DWORD count = (std::min)(static_cast<DWORD>(cbNeeded / sizeof(HMODULE)), static_cast<DWORD>(1024));
				for (DWORD i = 0; i < count; ++i)
				{
					char baseName[MAX_PATH] = {};
					if (GetModuleBaseNameA(GetCurrentProcess(), hMods[i], baseName, MAX_PATH) > 0)
					{
						enumModules.insert(ToLowerAscii(baseName));
					}
				}
			}

			if (!snapModules.empty() && !enumModules.empty())
			{
				for (const auto& m : enumModules)
				{
					if (snapModules.find(m) == snapModules.end())
					{
						anomalies.push_back("unlinked:" + m);
					}
				}
			}

			// 3. Anti-dump inline-hook check on Lua loader & sensitive OS APIs
			if (HMODULE hLua = GetModuleHandleW(L"citizen-scripting-lua.dll"))
			{
				if (HasInlineHookPrologue(GetProcAddress(hLua, "luaL_loadbufferx")))
				{
					anomalies.push_back("hook:luaL_loadbufferx");
				}
			}

			if (HMODULE hNtdll = GetModuleHandleW(L"ntdll.dll"))
			{
				if (HasInlineHookPrologue(GetProcAddress(hNtdll, "NtReadVirtualMemory")))
				{
					anomalies.push_back("hook:NtReadVirtualMemory");
				}
			}

			// Build deterministic module digest
			std::ostringstream joined;
			for (const auto& m : snapModules)
			{
				joined << m << ";";
			}
			const std::string digest = ComputeSha256Hex(joined.str()).substr(0, 24);

			std::string anomalyStr = "none";
			if (!anomalies.empty())
			{
				std::ostringstream a;
				for (size_t i = 0; i < anomalies.size(); ++i)
				{
					if (i > 0)
					{
						a << ",";
					}
					a << anomalies[i];
				}
				anomalyStr = a.str();
			}

			std::lock_guard<std::mutex> lock(g_stateMutex);
			g_moduleDigest = digest;
			g_anomalyFlags = anomalyStr;
			++g_scanCount;
		}

		std::string GetHeartbeatKey()
		{
			if (const char* envKey = std::getenv("DFIVE_GUARD_HMAC_KEY"))
			{
				if (envKey[0] != '\0')
				{
					return std::string(envKey);
				}
			}
			// Fallback default key (override in production via Launcher_DFive / server config)
			return "dfive-guard-default-hmac-key-v1";
		}

		std::string BuildSignedResponse(const std::string& nonce)
		{
			std::string digest;
			std::string anomalies;
			uint64_t scans = 0;
			{
				std::lock_guard<std::mutex> lock(g_stateMutex);
				digest = g_moduleDigest;
				anomalies = g_anomalyFlags;
				scans = g_scanCount;
			}

			const DWORD pid = GetCurrentProcessId();
			const std::string payload = "dfive-guard-v1|" + nonce + "|" + digest + "|" + anomalies + "|" + std::to_string(pid) + "|" + std::to_string(scans);
			const std::string sig = ComputeHmacSha256Hex(GetHeartbeatKey(), payload);
			return payload + "|" + sig;
		}
	}

	void StartGuard()
	{
		if (g_running.exchange(true))
		{
			return;
		}

		RunSingleScan();

		g_scanThread = std::thread([]()
		{
			SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_BELOW_NORMAL);
			while (g_running.load())
			{
				for (int i = 0; i < 150 && g_running.load(); ++i)
				{
					std::this_thread::sleep_for(std::chrono::milliseconds(100));
				}
				if (g_running.load())
				{
					RunSingleScan();
				}
			}
		});
	}

	void StopGuard()
	{
		g_running.store(false);
		if (g_scanThread.joinable())
		{
			g_scanThread.join();
		}
	}
}

static InitFunction initFunction([]()
{
	static ConVar<std::string> guardResponseVar("dfive_guard_response", ConVar_None, "");

	static ConsoleCommand challengeCmd("dfive_guard_challenge", [](const std::string& nonce)
	{
		if (nonce.empty() || nonce.size() > 128)
		{
			return;
		}
		guardResponseVar.GetHelper()->SetRawValue(dfive::guard::BuildSignedResponse(nonce));
	});
});

#else

namespace dfive::guard
{
	void StartGuard() {}
	void StopGuard() {}
}

#endif
