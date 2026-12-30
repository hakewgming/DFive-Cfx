/*
 * This file is part of the Cfx project - https://cfx.re/
 *
 * See LICENSE in the root of the source tree for information
 * regarding licensing.
 */

#include "StdInc.h"
#include <CommCtrl.h>
#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <condition_variable>
#include <cwctype>
#include <memory>
#include <mutex>
#include <string>
#include <thread>

#ifdef LAUNCHER_PERSONALITY_MAIN
#include <shobjidl.h>
#include <ShellScalingApi.h>
#include <CfxState.h>
#include <HostSharedData.h>

#include "launcher.rc.h"

namespace Gdiplus
{
	using std::min;
	using std::max;
}
#include <objidl.h>
#include <gdiplus.h>

#pragma comment(lib, "delayimp.lib")
#pragma comment(lib, "gdiplus.lib")
#pragma comment(lib, "msimg32.lib")
#pragma comment(lib, "shcore.lib")

namespace
{
	// AAA Obsidian + Neon Orange + Cyber Cyan Chamfered Splash dimensions (logical px at 96 DPI)
	constexpr int kSplashLogicalW = 580;
	constexpr int kSplashLogicalH = 116;
	constexpr int kShadowPadX = 24;
	constexpr int kShadowPadTop = 18;
	constexpr int kShadowPadBottom = 30;
	constexpr float kChamferMajor = 18.0f;
	constexpr float kChamferMinor = 6.0f;

	constexpr UINT_PTR kAnimTimerId = 1;
	constexpr UINT kAnimIntervalMs = 16; // ~60 FPS
	constexpr UINT kMsgUpdateState = WM_APP + 101;
	constexpr UINT kMsgDestroySplash = WM_APP + 102;

	class DPIScaler
	{
	public:
		DPIScaler()
			: dpiX(96), dpiY(96)
		{
		}

		void SetScale(UINT x, UINT y)
		{
			dpiX = (x > 0) ? x : 96;
			dpiY = (y > 0) ? y : 96;
		}

		float Scale() const
		{
			return static_cast<float>(dpiX) / 96.0f;
		}

		int ScaleX(int x) const
		{
			return MulDiv(x, dpiX, 96);
		}

		int ScaleY(int y) const
		{
			return MulDiv(y, dpiY, 96);
		}

	private:
		UINT dpiX;
		UINT dpiY;
	} g_dpi;

	struct SharedSplashData
	{
		std::mutex mutex;
		std::wstring titleText;
		std::wstring subtitleText;
		double targetProgress = -1.0;
		bool indeterminate = true;
		bool dirty = true;
	} g_shared;

	struct SplashUiThreadState
	{
		HWND rootWindow = nullptr;
		UINT taskbarMsg = 0;
		ITaskbarList3* tbList = nullptr;

		ULONG_PTR gdiplusToken = 0;
		bool gdiplusStarted = false;

		HDC memDC = nullptr;
		HBITMAP dibBitmap = nullptr;
		HBITMAP oldBitmap = nullptr;
		void* dibBits = nullptr;
		int surfaceW = 0;
		int surfaceH = 0;

		std::unique_ptr<Gdiplus::Bitmap> logoBitmap;
		std::unique_ptr<Gdiplus::Bitmap> cityBitmap;

		// Local snapshots read on the dedicated UI thread
		std::wstring titleText;
		std::wstring subtitleText;
		double targetProgress = -1.0;
		double displayedProgress = 0.0;
		bool indeterminate = true;
		float spinAngle = -90.0f;
		float scanPhase = 0.0f;
		ULONGLONG lastTickMs = 0;

		bool closeHovered = false;
		bool trackingMouse = false;
	} g_uui;

	struct ReadySignal
	{
		std::mutex mutex;
		std::condition_variable cv;
		bool ready = false;
	};

	template<typename T>
	T ClampVal(T v, T lo, T hi)
	{
		return (v < lo) ? lo : ((v > hi) ? hi : v);
	}

	std::mutex g_lifecycleMutex;
	std::thread g_uiThread;
	std::atomic<HWND> g_publicHwnd{ nullptr };
	std::atomic<bool> g_canceled{ false };

	std::wstring ToLowerWide(const std::wstring& s)
	{
		std::wstring out = s;
		for (auto& ch : out)
		{
			ch = static_cast<wchar_t>(towlower(ch));
		}
		return out;
	}

	void ReplaceAllCaseInsensitive(std::wstring& text, const std::wstring& needle, const std::wstring& replacement)
	{
		if (needle.empty())
		{
			return;
		}

		std::wstring lowerText = ToLowerWide(text);
		std::wstring lowerNeedle = ToLowerWide(needle);

		size_t pos = 0;
		while ((pos = lowerText.find(lowerNeedle, pos)) != std::wstring::npos)
		{
			text.replace(pos, needle.size(), replacement);
			lowerText.replace(pos, lowerNeedle.size(), ToLowerWide(replacement));
			pos += replacement.size();
		}
	}

	// Localize bootstrapper / Rockstar / Cfx status strings to natural Vietnamese (UTF-16 \uXXXX escapes)
	std::wstring LocalizeStatusText(const wchar_t* rawText)
	{
		if (!rawText || !rawText[0])
		{
			return L"";
		}

		std::wstring s(rawText);
		while (!s.empty() && (s.back() == L' ' || s.back() == L'\r' || s.back() == L'\n'))
		{
			s.pop_back();
		}

		if (s.empty())
		{
			return L"";
		}

		const std::wstring low = ToLowerWide(s);

		if (low.find(L"waiting on the rockstar games launcher") != std::wstring::npos ||
			low.find(L"waiting for rockstar games launcher") != std::wstring::npos ||
			low.find(L"rockstar games launcher") != std::wstring::npos)
		{
			return L"\u0110ang ch\u1EDD Rockstar Games Launcher...";
		}

		if (low.find(L"connecting to rockstar") != std::wstring::npos ||
			low.find(L"rockstar games services") != std::wstring::npos)
		{
			return L"\u0110ang k\u1EBFt n\u1ED1i t\u1EDBi Rockstar Games Services...";
		}

		if (low.find(L"signing in") != std::wstring::npos)
		{
			return L"\u0110ang \u0111\u0103ng nh\u1EADp Social Club...";
		}

		if (low.find(L"starting ") == 0 || low == L"starting" || low == L"starting...")
		{
			return L"\u0110ang kh\u1EDFi \u0111\u1ED9ng Dual Fate...";
		}

		if (low.find(L"checking for updates") != std::wstring::npos ||
			low.find(L"verifying content") != std::wstring::npos)
		{
			return L"\u0110ang ki\u1EC3m tra b\u1EA3n c\u1EADp nh\u1EADt...";
		}

		if (low.find(L"verifying game content") != std::wstring::npos)
		{
			return L"\u0110ang x\u00E1c th\u1EF1c d\u1EEF li\u1EC7u game...";
		}

		if (low.find(L"updating game storage") != std::wstring::npos)
		{
			return L"\u0110ang c\u1EADp nh\u1EADt b\u1ED9 nh\u1EDB \u0111\u1EC7m game...";
		}

		if (low.find(L"updating ") == 0 || low == L"updating..." || low == L"updating" ||
			low == L"downloading..." || low == L"downloading")
		{
			return L"\u0110ang t\u1EA3i b\u1EA3n c\u1EADp nh\u1EADt...";
		}

		if (low.find(L"downloaded ") == 0)
		{
			return L"\u0110ang t\u1EA3i " + s.substr(11);
		}

		if (low.find(L"downloading ") == 0)
		{
			return L"\u0110ang t\u1EA3i " + s.substr(12);
		}

		if (low.find(L"extracting ") == 0)
		{
			if (low.find(L"(scanning)") != std::wstring::npos)
			{
				return L"\u0110ang qu\u00E9t d\u1EEF li\u1EC7u c\u00E0i \u0111\u1EB7t...";
			}
			return L"\u0110ang gi\u1EA3i n\u00E9n " + s.substr(11);
		}

		if (low == L"extracting..." || low == L"installing..." || low.find(L"installing ") == 0)
		{
			return L"\u0110ang c\u00E0i \u0111\u1EB7t d\u1EEF li\u1EC7u...";
		}

		if (low.find(L"patching ") == 0)
		{
			return L"\u0110ang v\u00E1 " + s.substr(9);
		}

		if (low.find(L"checking ") == 0)
		{
			return L"\u0110ang ki\u1EC3m tra " + s.substr(9);
		}

		if (low.find(L"bootstrapping") != std::wstring::npos ||
			low.find(L"initializing") != std::wstring::npos)
		{
			return L"\u0110ang kh\u1EDFi t\u1EA1o h\u1EC7 th\u1ED1ng...";
		}

		if (low.find(L"transitioning to another build") != std::wstring::npos)
		{
			return L"\u0110ang chuy\u1EC3n phi\u00EAn b\u1EA3n game...";
		}

		if (low == L"dual fate roleplay" || low == L"dfive client")
		{
			return L"\u0110ang kh\u1EDFi t\u1EA1o h\u1EC7 th\u1ED1ng...";
		}

		// Strip any residual FiveM / Client naming
		ReplaceAllCaseInsensitive(s, L"DFive Client", L"Dual Fate");
		ReplaceAllCaseInsensitive(s, L"FiveM", L"Dual Fate");
		return s;
	}

	std::unique_ptr<Gdiplus::Bitmap> LoadEmbeddedPngBitmap(UINT resourceId)
	{
		HMODULE hMod = GetModuleHandleW(nullptr);
		HRSRC hRes = FindResourceW(hMod, MAKEINTRESOURCEW(resourceId), L"MEOW");
		if (!hRes)
		{
			return nullptr;
		}

		HGLOBAL hData = LoadResource(hMod, hRes);
		if (!hData)
		{
			return nullptr;
		}

		DWORD dataSize = SizeofResource(hMod, hRes);
		void* pData = LockResource(hData);
		if (!pData || dataSize == 0)
		{
			return nullptr;
		}

		HGLOBAL hMem = GlobalAlloc(GMEM_MOVEABLE, dataSize);
		if (!hMem)
		{
			return nullptr;
		}

		void* pMem = GlobalLock(hMem);
		if (!pMem)
		{
			GlobalFree(hMem);
			return nullptr;
		}

		memcpy(pMem, pData, dataSize);
		GlobalUnlock(hMem);

		IStream* pStream = nullptr;
		if (FAILED(CreateStreamOnHGlobal(hMem, TRUE, &pStream)))
		{
			GlobalFree(hMem);
			return nullptr;
		}

		std::unique_ptr<Gdiplus::Bitmap> decoded(Gdiplus::Bitmap::FromStream(pStream));
		std::unique_ptr<Gdiplus::Bitmap> independent;

		if (decoded && decoded->GetLastStatus() == Gdiplus::Ok && decoded->GetWidth() > 0 && decoded->GetHeight() > 0)
		{
			UINT w = decoded->GetWidth();
			UINT h = decoded->GetHeight();
			independent = std::make_unique<Gdiplus::Bitmap>(w, h, PixelFormat32bppPARGB);
			if (independent && independent->GetLastStatus() == Gdiplus::Ok)
			{
				Gdiplus::Graphics copyGfx(independent.get());
				copyGfx.SetCompositingMode(Gdiplus::CompositingModeSourceCopy);
				copyGfx.DrawImage(decoded.get(), 0, 0, static_cast<INT>(w), static_cast<INT>(h));
			}
			else
			{
				independent.reset();
			}
		}

		decoded.reset();
		pStream->Release();
		return independent;
	}

	// AAA 45-degree symmetrical chamfered polygon (matches Launcher's clip-path aesthetic)
	void BuildChamferedPath(Gdiplus::GraphicsPath& path, float x, float y, float w, float h, float cutMajor, float cutMinor)
	{
		float cMaj = std::min(cutMajor, std::min(w, h) * 0.35f);
		float cMin = std::min(cutMinor, std::min(w, h) * 0.2f);
		Gdiplus::PointF pts[8] = {
			Gdiplus::PointF(x + cMaj, y),
			Gdiplus::PointF(x + w - cMin, y),
			Gdiplus::PointF(x + w, y + cMin),
			Gdiplus::PointF(x + w, y + h - cMaj),
			Gdiplus::PointF(x + w - cMaj, y + h),
			Gdiplus::PointF(x + cMin, y + h),
			Gdiplus::PointF(x, y + h - cMin),
			Gdiplus::PointF(x, y + cMaj),
		};
		path.Reset();
		path.AddPolygon(pts, 8);
		path.CloseFigure();
	}

	RECT GetCardClientRect()
	{
		const int padX = g_dpi.ScaleX(kShadowPadX);
		const int padTop = g_dpi.ScaleY(kShadowPadTop);
		const int capW = g_dpi.ScaleX(kSplashLogicalW);
		const int capH = g_dpi.ScaleY(kSplashLogicalH);
		RECT rc = { padX, padTop, padX + capW, padTop + capH };
		return rc;
	}

	RECT GetCloseButtonClientRect()
	{
		const RECT card = GetCardClientRect();
		const int btnSize = g_dpi.ScaleX(22);
		const int marginRight = g_dpi.ScaleX(10);
		const int marginTop = g_dpi.ScaleY(9);
		RECT rc = {
			card.right - marginRight - btnSize,
			card.top + marginTop,
			card.right - marginRight,
			card.top + marginTop + btnSize
		};
		return rc;
	}

	void ReleaseSurface()
	{
		if (g_uui.memDC)
		{
			if (g_uui.oldBitmap)
			{
				SelectObject(g_uui.memDC, g_uui.oldBitmap);
				g_uui.oldBitmap = nullptr;
			}
			DeleteDC(g_uui.memDC);
			g_uui.memDC = nullptr;
		}

		if (g_uui.dibBitmap)
		{
			DeleteObject(g_uui.dibBitmap);
			g_uui.dibBitmap = nullptr;
		}

		g_uui.dibBits = nullptr;
		g_uui.surfaceW = 0;
		g_uui.surfaceH = 0;
	}

	bool EnsureSurface(int width, int height)
	{
		if (g_uui.memDC && g_uui.dibBitmap && g_uui.surfaceW == width && g_uui.surfaceH == height)
		{
			return true;
		}

		ReleaseSurface();

		HDC screenDC = GetDC(nullptr);
		g_uui.memDC = CreateCompatibleDC(screenDC);
		ReleaseDC(nullptr, screenDC);
		if (!g_uui.memDC)
		{
			return false;
		}

		BITMAPINFO bmi = {};
		bmi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
		bmi.bmiHeader.biWidth = width;
		bmi.bmiHeader.biHeight = -height; // top-down DIB
		bmi.bmiHeader.biPlanes = 1;
		bmi.bmiHeader.biBitCount = 32;
		bmi.bmiHeader.biCompression = BI_RGB;

		g_uui.dibBitmap = CreateDIBSection(g_uui.memDC, &bmi, DIB_RGB_COLORS, &g_uui.dibBits, nullptr, 0);
		if (!g_uui.dibBitmap || !g_uui.dibBits)
		{
			ReleaseSurface();
			return false;
		}

		g_uui.oldBitmap = static_cast<HBITMAP>(SelectObject(g_uui.memDC, g_uui.dibBitmap));
		g_uui.surfaceW = width;
		g_uui.surfaceH = height;
		return true;
	}

	void SyncSharedStateToUiThread()
	{
		bool progressChanged = false;
		bool newIndeterminate = true;
		double newTarget = -1.0;

		{
			std::lock_guard<std::mutex> lock(g_shared.mutex);
			if (g_shared.dirty)
			{
				g_uui.titleText = g_shared.titleText;
				g_uui.subtitleText = g_shared.subtitleText;
				if (g_uui.indeterminate != g_shared.indeterminate ||
					std::fabs(g_uui.targetProgress - g_shared.targetProgress) > 0.01)
				{
					progressChanged = true;
				}
				g_uui.indeterminate = g_shared.indeterminate;
				g_uui.targetProgress = g_shared.targetProgress;
				newIndeterminate = g_uui.indeterminate;
				newTarget = g_uui.targetProgress;
				g_shared.dirty = false;
			}
		}

		if (progressChanged && g_uui.tbList && g_uui.rootWindow)
		{
			if (newIndeterminate)
			{
				g_uui.tbList->SetProgressState(g_uui.rootWindow, TBPF_INDETERMINATE);
			}
			else
			{
				g_uui.tbList->SetProgressState(g_uui.rootWindow, TBPF_NORMAL);
				g_uui.tbList->SetProgressValue(
					g_uui.rootWindow,
					static_cast<ULONGLONG>(ClampVal(newTarget, 0.0, 100.0)),
					100);
			}
		}
	}

	std::wstring GetActiveStatusLine()
	{
		if (!g_uui.subtitleText.empty())
		{
			return g_uui.subtitleText;
		}
		if (!g_uui.titleText.empty())
		{
			return g_uui.titleText;
		}
		return L"\u0110ang kh\u1EDFi \u0111\u1ED9ng Dual Fate...";
	}

	void RenderSplashFrame()
	{
		if (!g_uui.rootWindow || !g_uui.gdiplusStarted)
		{
			return;
		}

		const float s = g_dpi.Scale();
		const int capW = g_dpi.ScaleX(kSplashLogicalW);
		const int capH = g_dpi.ScaleY(kSplashLogicalH);
		const int padX = g_dpi.ScaleX(kShadowPadX);
		const int padTop = g_dpi.ScaleY(kShadowPadTop);
		const int padBottom = g_dpi.ScaleY(kShadowPadBottom);
		const int surfW = capW + padX * 2;
		const int surfH = capH + padTop + padBottom;

		if (!EnsureSurface(surfW, surfH))
		{
			return;
		}

		// Clear premultiplied ARGB buffer to 100% transparent
		memset(g_uui.dibBits, 0, static_cast<size_t>(surfW) * static_cast<size_t>(surfH) * 4);

		Gdiplus::Bitmap surfaceBmp(
			surfW,
			surfH,
			surfW * 4,
			PixelFormat32bppPARGB,
			static_cast<BYTE*>(g_uui.dibBits));

		Gdiplus::Graphics g(&surfaceBmp);
		g.SetSmoothingMode(Gdiplus::SmoothingModeHighQuality);
		g.SetInterpolationMode(Gdiplus::InterpolationModeHighQualityBicubic);
		g.SetPixelOffsetMode(Gdiplus::PixelOffsetModeHighQuality);
		g.SetTextRenderingHint(Gdiplus::TextRenderingHintAntiAliasGridFit);

		const float cx = static_cast<float>(padX);
		const float cy = static_cast<float>(padTop);
		const float cw = static_cast<float>(capW);
		const float ch = static_cast<float>(capH);
		const float cutMaj = kChamferMajor * s;
		const float cutMin = kChamferMinor * s;

		// 1. Soft multi-layered obsidian drop shadow
		struct ShadowLayer
		{
			float dy;
			float inflate;
			BYTE alpha;
		};
		const ShadowLayer shadows[] = {
			{ 13.0f, 8.0f, 12 },
			{ 10.0f, 5.5f, 18 },
			{ 7.5f,  3.5f, 24 },
			{ 5.0f,  1.8f, 34 },
			{ 2.5f,  0.5f, 42 },
		};
		for (const auto& sh : shadows)
		{
			Gdiplus::GraphicsPath sp;
			BuildChamferedPath(
				sp,
				cx - sh.inflate * s,
				cy + sh.dy * s - sh.inflate * 0.35f * s,
				cw + sh.inflate * 2.0f * s,
				ch + sh.inflate * 0.75f * s,
				cutMaj + sh.inflate * 0.45f * s,
				cutMin + sh.inflate * 0.25f * s);
			Gdiplus::SolidBrush sb(Gdiplus::Color(sh.alpha, 2, 3, 6));
			g.FillPath(&sb, &sp);
		}

		// 2. Main AAA chamfered clipping region
		Gdiplus::GraphicsPath cardPath;
		BuildChamferedPath(cardPath, cx, cy, cw, ch, cutMaj, cutMin);

		Gdiplus::GraphicsState clipState = g.Save();
		g.SetClip(&cardPath, Gdiplus::CombineModeReplace);

		// Base Obsidian Dark Glass (#0A0B0E, ~93% opacity)
		{
			Gdiplus::SolidBrush baseBrush(Gdiplus::Color(238, 10, 11, 14));
			g.FillRectangle(&baseBrush, cx, cy, cw, ch);
		}

		// Right-side Dual Fate skyline artwork (~52% width)
		if (g_uui.cityBitmap)
		{
			const float imgAreaX = cx + cw * 0.48f;
			const float imgAreaW = cw * 0.52f;
			const float imgAreaH = ch;

			const float srcW = static_cast<float>(g_uui.cityBitmap->GetWidth());
			const float srcH = static_cast<float>(g_uui.cityBitmap->GetHeight());
			const float dstRatio = imgAreaW / imgAreaH;
			const float srcRatio = srcW / srcH;

			float cropX = 0.0f, cropY = 0.0f, cropW = srcW, cropH = srcH;
			if (srcRatio > dstRatio)
			{
				cropW = srcH * dstRatio;
				cropX = (srcW - cropW) * 0.5f;
			}
			else
			{
				cropH = srcW / dstRatio;
				cropY = (srcH - cropH) * 0.42f;
			}

			g.DrawImage(
				g_uui.cityBitmap.get(),
				Gdiplus::RectF(imgAreaX, cy, imgAreaW, imgAreaH),
				cropX, cropY, cropW, cropH,
				Gdiplus::UnitPixel);
		}

		// Feathered diagonal blend from Obsidian #0A0B0E -> transparent into skyline
		{
			Gdiplus::PointF gradStart(cx + cw * 0.47f, cy + ch * 0.14f);
			Gdiplus::PointF gradEnd(cx + cw * 0.78f, cy + ch * 0.62f);

			Gdiplus::LinearGradientBrush diagBrush(
				gradStart,
				gradEnd,
				Gdiplus::Color(255, 10, 11, 14),
				Gdiplus::Color(0, 10, 11, 14));
			diagBrush.SetWrapMode(Gdiplus::WrapModeTileFlipX);

			Gdiplus::Color diagColors[4] = {
				Gdiplus::Color(255, 10, 11, 14),
				Gdiplus::Color(246, 10, 11, 14),
				Gdiplus::Color(140, 10, 11, 14),
				Gdiplus::Color(28, 10, 11, 14)
			};
			Gdiplus::REAL diagPos[4] = { 0.0f, 0.28f, 0.64f, 1.0f };
			diagBrush.SetInterpolationColors(diagColors, diagPos, 4);

			Gdiplus::SolidBrush leftSeal(Gdiplus::Color(238, 10, 11, 14));
			g.FillRectangle(&leftSeal, cx, cy, cw * 0.49f, ch);
			g.FillRectangle(&diagBrush, cx + cw * 0.47f, cy, cw * 0.53f, ch);
		}

		// Subtle orange ambient bloom near left logo & dark right vignette for % readability
		{
			Gdiplus::LinearGradientBrush leftAura(
				Gdiplus::PointF(cx, cy),
				Gdiplus::PointF(cx + cw * 0.30f, cy + ch),
				Gdiplus::Color(30, 255, 122, 24),
				Gdiplus::Color(0, 255, 122, 24));
			g.FillRectangle(&leftAura, cx, cy, cw * 0.32f, ch);

			Gdiplus::LinearGradientBrush rightVig(
				Gdiplus::PointF(cx + cw * 0.72f, cy),
				Gdiplus::PointF(cx + cw, cy),
				Gdiplus::Color(0, 10, 11, 14),
				Gdiplus::Color(215, 10, 11, 14));
			g.FillRectangle(&rightVig, cx + cw * 0.72f, cy, cw * 0.28f, ch);
		}

		// Subtle top obsidian glass sheen
		{
			Gdiplus::LinearGradientBrush sheen(
				Gdiplus::PointF(cx, cy),
				Gdiplus::PointF(cx, cy + ch * 0.42f),
				Gdiplus::Color(15, 255, 255, 255),
				Gdiplus::Color(0, 255, 255, 255));
			g.FillRectangle(&sheen, cx, cy, cw, ch * 0.42f);
		}

		// Bottom sleek AAA progress bar (inside card bottom edge, 3.5px)
		{
			const float barH = 3.5f * s;
			const float barY = cy + ch - barH;
			const float barX = cx;
			const float barW = cw;

			Gdiplus::SolidBrush barTrack(Gdiplus::Color(28, 255, 255, 255));
			g.FillRectangle(&barTrack, barX, barY, barW, barH);

			if (!g_uui.indeterminate)
			{
				const float frac = static_cast<float>(ClampVal(g_uui.displayedProgress, 0.0, 100.0) / 100.0);
				const float fillW = std::max(8.0f * s, barW * frac);
				Gdiplus::LinearGradientBrush barGrad(
					Gdiplus::PointF(barX, barY),
					Gdiplus::PointF(barX + fillW, barY),
					Gdiplus::Color(255, 255, 106, 0),
					Gdiplus::Color(255, 255, 154, 46));
				g.FillRectangle(&barGrad, barX, barY, fillW, barH);
			}
			else
			{
				const float segW = barW * 0.28f;
				const float travel = barW + segW;
				const float segX = barX - segW + travel * g_uui.scanPhase;
				Gdiplus::LinearGradientBrush scanGrad(
					Gdiplus::PointF(segX, barY),
					Gdiplus::PointF(segX + segW, barY),
					Gdiplus::Color(0, 255, 122, 24),
					Gdiplus::Color(0, 44, 230, 214));
				Gdiplus::Color scanColors[4] = {
					Gdiplus::Color(0, 255, 106, 0),
					Gdiplus::Color(255, 255, 122, 24),
					Gdiplus::Color(255, 255, 162, 56),
					Gdiplus::Color(0, 44, 230, 214)
				};
				Gdiplus::REAL scanPos[4] = { 0.0f, 0.35f, 0.72f, 1.0f };
				scanGrad.SetInterpolationColors(scanColors, scanPos, 4);
				g.FillRectangle(&scanGrad, segX, barY, segW, barH);
			}
		}

		g.Restore(clipState);

		// 3. Outer tactical hairline border + Neon Orange top-left chamfer accent
		{
			Gdiplus::GraphicsPath borderPath;
			BuildChamferedPath(
				borderPath,
				cx + 0.5f * s,
				cy + 0.5f * s,
				cw - 1.0f * s,
				ch - 1.0f * s,
				cutMaj,
				cutMin);
			Gdiplus::Pen borderPen(Gdiplus::Color(42, 255, 255, 255), 1.0f * s);
			g.DrawPath(&borderPen, &borderPath);

			// Crisp Neon Orange accent along top-left 45-degree chamfer + leading top edge
			Gdiplus::PointF accentPts[3] = {
				Gdiplus::PointF(cx + 0.8f * s, cy + cutMaj + 16.0f * s),
				Gdiplus::PointF(cx + 0.8f * s, cy + cutMaj),
				Gdiplus::PointF(cx + cutMaj, cy + 0.8f * s)
			};
			Gdiplus::PointF accentTopEnd(cx + cutMaj + 96.0f * s, cy + 0.8f * s);

			Gdiplus::LinearGradientBrush accentGrad(
				Gdiplus::PointF(cx, cy + cutMaj + 16.0f * s),
				accentTopEnd,
				Gdiplus::Color(255, 255, 106, 0),
				Gdiplus::Color(0, 255, 154, 46));
			Gdiplus::Pen accentPen(&accentGrad, 2.2f * s);
			accentPen.SetLineJoin(Gdiplus::LineJoinMiter);
			g.DrawLines(&accentPen, accentPts, 3);
			g.DrawLine(&accentPen, accentPts[2], accentTopEnd);
		}

		// 4. Left: Circular Progress Ring (66px diameter, 3.8px stroke) + New DF Logo
		{
			const float ringDia = 66.0f * s;
			const float ringX = cx + 26.0f * s;
			const float ringY = cy + (ch - 3.5f * s - ringDia) * 0.5f;
			const Gdiplus::RectF ringRect(ringX, ringY, ringDia, ringDia);

			// Inner obsidian disc
			Gdiplus::SolidBrush innerDisc(Gdiplus::Color(175, 10, 12, 18));
			g.FillEllipse(&innerDisc, ringRect);

			// Track ring: rgba(255, 255, 255, 0.10)
			Gdiplus::Pen trackPen(Gdiplus::Color(28, 255, 255, 255), 3.6f * s);
			g.DrawEllipse(&trackPen, ringRect);

			float startAngle = -90.0f;
			float sweepAngle = 108.0f;
			if (!g_uui.indeterminate)
			{
				double clamped = ClampVal(g_uui.displayedProgress, 0.0, 100.0);
				startAngle = -90.0f;
				sweepAngle = std::max(5.0f, static_cast<float>(clamped * 3.6));
			}
			else
			{
				startAngle = g_uui.spinAngle;
				sweepAngle = 112.0f;
			}

			// Neon orange outer glow
			Gdiplus::Pen glowOuter(Gdiplus::Color(34, 255, 106, 0), 9.5f * s);
			glowOuter.SetStartCap(Gdiplus::LineCapRound);
			glowOuter.SetEndCap(Gdiplus::LineCapRound);
			g.DrawArc(&glowOuter, ringRect, startAngle, sweepAngle);

			Gdiplus::Pen glowInner(Gdiplus::Color(76, 255, 138, 36), 6.0f * s);
			glowInner.SetStartCap(Gdiplus::LineCapRound);
			glowInner.SetEndCap(Gdiplus::LineCapRound);
			g.DrawArc(&glowInner, ringRect, startAngle, sweepAngle);

			// Crisp Neon Orange gradient arc (#FF6A00 -> #FF9A2E)
			Gdiplus::LinearGradientBrush arcGrad(
				Gdiplus::PointF(ringX, ringY),
				Gdiplus::PointF(ringX + ringDia, ringY + ringDia),
				Gdiplus::Color(255, 255, 106, 0),
				Gdiplus::Color(255, 255, 154, 46));
			Gdiplus::Pen arcPen(&arcGrad, 3.8f * s);
			arcPen.SetStartCap(Gdiplus::LineCapRound);
			arcPen.SetEndCap(Gdiplus::LineCapRound);
			g.DrawArc(&arcPen, ringRect, startAngle, sweepAngle);

			// Centered new DF logo inside the ring
			if (g_uui.logoBitmap)
			{
				const float logoSize = 40.0f * s;
				const float logoX = ringX + (ringDia - logoSize) * 0.5f;
				const float logoY = ringY + (ringDia - logoSize) * 0.5f;
				g.DrawImage(g_uui.logoBitmap.get(), logoX, logoY, logoSize, logoSize);
			}
		}

		// 5. Center: "DUAL FATE" + Cyber Cyan "• GUARD" tactical badge + Vietnamese status line
		{
			const float textLeft = cx + 110.0f * s;
			const float textMaxW = 340.0f * s;

			Gdiplus::FontFamily segoe(L"Segoe UI");
			Gdiplus::Font titleFont(&segoe, 16.0f * s, Gdiplus::FontStyleBold, Gdiplus::UnitPixel);
			Gdiplus::Font pillFont(&segoe, 9.5f * s, Gdiplus::FontStyleBold, Gdiplus::UnitPixel);
			Gdiplus::Font statusFont(&segoe, 13.0f * s, Gdiplus::FontStyleRegular, Gdiplus::UnitPixel);

			const wchar_t* brandTitle = L"DUAL FATE";
			Gdiplus::RectF titleBounds;
			Gdiplus::StringFormat tightFmt(Gdiplus::StringFormat::GenericTypographic());
			tightFmt.SetFormatFlags(Gdiplus::StringFormatFlagsMeasureTrailingSpaces | Gdiplus::StringFormatFlagsNoWrap);
			g.MeasureString(brandTitle, -1, &titleFont, Gdiplus::PointF(textLeft, cy + 28.0f * s), &tightFmt, &titleBounds);

			Gdiplus::SolidBrush titleBrush(Gdiplus::Color(252, 248, 250, 252));
			g.DrawString(brandTitle, -1, &titleFont, Gdiplus::PointF(textLeft, cy + 28.0f * s), &tightFmt, &titleBrush);

			// Cyber Cyan (#2CE6D6) chamfered "• GUARD" badge
			const float pillX = textLeft + titleBounds.Width + 11.0f * s;
			const float pillH = 20.0f * s;
			const float pillW = 68.0f * s;
			const float pillY = cy + 28.0f * s + (titleBounds.Height - pillH) * 0.5f;

			Gdiplus::GraphicsPath pillPath;
			BuildChamferedPath(pillPath, pillX, pillY, pillW, pillH, 5.0f * s, 2.0f * s);

			Gdiplus::SolidBrush pillFill(Gdiplus::Color(36, 44, 230, 214));
			g.FillPath(&pillFill, &pillPath);

			Gdiplus::Pen pillBorder(Gdiplus::Color(115, 44, 230, 214), 1.0f * s);
			g.DrawPath(&pillBorder, &pillPath);

			const float dotD = 5.5f * s;
			Gdiplus::SolidBrush dotBrush(Gdiplus::Color(255, 44, 230, 214));
			g.FillEllipse(&dotBrush, pillX + 9.0f * s, pillY + (pillH - dotD) * 0.5f, dotD, dotD);

			Gdiplus::SolidBrush guardBrush(Gdiplus::Color(245, 114, 245, 234));
			Gdiplus::StringFormat pillStrFmt(Gdiplus::StringFormat::GenericTypographic());
			pillStrFmt.SetLineAlignment(Gdiplus::StringAlignmentCenter);
			pillStrFmt.SetFormatFlags(Gdiplus::StringFormatFlagsNoWrap);
			g.DrawString(
				L"GUARD",
				-1,
				&pillFont,
				Gdiplus::RectF(pillX + 19.0f * s, pillY, pillW - 21.0f * s, pillH),
				&pillStrFmt,
				&guardBrush);

			// Bottom row: Vietnamese status text (#CBD5E1)
			const std::wstring statusLine = GetActiveStatusLine();
			Gdiplus::SolidBrush statusBrush(Gdiplus::Color(235, 203, 213, 225));
			Gdiplus::StringFormat statusFmt;
			statusFmt.SetFormatFlags(Gdiplus::StringFormatFlagsNoWrap);
			statusFmt.SetTrimming(Gdiplus::StringTrimmingEllipsisCharacter);
			statusFmt.SetAlignment(Gdiplus::StringAlignmentNear);
			statusFmt.SetLineAlignment(Gdiplus::StringAlignmentNear);

			g.DrawString(
				statusLine.c_str(),
				-1,
				&statusFont,
				Gdiplus::RectF(textLeft, cy + 58.0f * s, textMaxW, 24.0f * s),
				&statusFmt,
				&statusBrush);
		}

		// 6. Right: Neon Orange Percentage (#FF9A2E) when determinate
		if (!g_uui.indeterminate)
		{
			int pctInt = ClampVal(static_cast<int>(std::lround(g_uui.displayedProgress)), 0, 100);
			wchar_t pctBuf[16] = {};
			swprintf_s(pctBuf, L"%d%%", pctInt);

			Gdiplus::FontFamily segoe(L"Segoe UI");
			Gdiplus::Font pctFont(&segoe, 22.0f * s, Gdiplus::FontStyleBold, Gdiplus::UnitPixel);

			Gdiplus::StringFormat pctFmt;
			pctFmt.SetAlignment(Gdiplus::StringAlignmentFar);
			pctFmt.SetLineAlignment(Gdiplus::StringAlignmentCenter);
			pctFmt.SetFormatFlags(Gdiplus::StringFormatFlagsNoWrap);

			Gdiplus::RectF pctRect(cx + cw - 118.0f * s, cy + 4.0f * s, 84.0f * s, ch - 8.0f * s);

			Gdiplus::SolidBrush pctShadow(Gdiplus::Color(165, 0, 0, 0));
			Gdiplus::RectF shadowRect = pctRect;
			shadowRect.Offset(0.0f, 1.5f * s);
			g.DrawString(pctBuf, -1, &pctFont, shadowRect, &pctFmt, &pctShadow);

			Gdiplus::SolidBrush pctBrush(Gdiplus::Color(255, 255, 154, 46));
			g.DrawString(pctBuf, -1, &pctFont, pctRect, &pctFmt, &pctBrush);
		}

		// 7. Subtle top-right close button (x) so user can cancel cleanly without task manager
		{
			const RECT closeRc = GetCloseButtonClientRect();
			const float bx = static_cast<float>(closeRc.left);
			const float by = static_cast<float>(closeRc.top);
			const float bw = static_cast<float>(closeRc.right - closeRc.left);
			const float bh = static_cast<float>(closeRc.bottom - closeRc.top);

			if (g_uui.closeHovered)
			{
				Gdiplus::GraphicsPath btnPath;
				BuildChamferedPath(btnPath, bx, by, bw, bh, 4.0f * s, 2.0f * s);
				Gdiplus::SolidBrush hoverBg(Gdiplus::Color(150, 255, 122, 24));
				g.FillPath(&hoverBg, &btnPath);
			}

			const float pad = 6.5f * s;
			Gdiplus::Pen xPen(
				g_uui.closeHovered ? Gdiplus::Color(255, 255, 255, 255) : Gdiplus::Color(145, 226, 232, 240),
				1.6f * s);
			xPen.SetStartCap(Gdiplus::LineCapRound);
			xPen.SetEndCap(Gdiplus::LineCapRound);
			g.DrawLine(&xPen, bx + pad, by + pad, bx + bw - pad, by + bh - pad);
			g.DrawLine(&xPen, bx + bw - pad, by + pad, bx + pad, by + bh - pad);
		}

		// Present premultiplied alpha frame in-place (pptDst = nullptr preserves position & Z-order without stealing focus)
		POINT ptSrc = { 0, 0 };
		SIZE wndSize = { surfW, surfH };
		BLENDFUNCTION blend = {};
		blend.BlendOp = AC_SRC_OVER;
		blend.BlendFlags = 0;
		blend.SourceConstantAlpha = 255;
		blend.AlphaFormat = AC_SRC_ALPHA;

		HDC screenDC = GetDC(nullptr);
		UpdateLayeredWindow(
			g_uui.rootWindow,
			screenDC,
			nullptr,
			&wndSize,
			g_uui.memDC,
			&ptSrc,
			0,
			&blend,
			ULW_ALPHA);
		ReleaseDC(nullptr, screenDC);
	}

	LRESULT CALLBACK UI_WndProc(HWND hWnd, UINT uMsg, WPARAM wParam, LPARAM lParam)
	{
		switch (uMsg)
		{
			case WM_NCHITTEST:
			{
				POINT pt = {
					static_cast<int>(static_cast<short>(LOWORD(lParam))),
					static_cast<int>(static_cast<short>(HIWORD(lParam)))
				};
				ScreenToClient(hWnd, &pt);

				const RECT closeRc = GetCloseButtonClientRect();
				if (PtInRect(&closeRc, pt))
				{
					return HTCLIENT;
				}

				const RECT cardRc = GetCardClientRect();
				if (PtInRect(&cardRc, pt))
				{
					// Native smooth dragging anywhere on the splash card
					return HTCAPTION;
				}

				return HTTRANSPARENT;
			}

			case WM_MOUSEMOVE:
			{
				POINT pt = {
					static_cast<int>(static_cast<short>(LOWORD(lParam))),
					static_cast<int>(static_cast<short>(HIWORD(lParam)))
				};
				const RECT closeRc = GetCloseButtonClientRect();
				const bool hovered = (PtInRect(&closeRc, pt) != FALSE);

				if (!g_uui.trackingMouse)
				{
					TRACKMOUSEEVENT tme = {};
					tme.cbSize = sizeof(tme);
					tme.dwFlags = TME_LEAVE;
					tme.hwndTrack = hWnd;
					TrackMouseEvent(&tme);
					g_uui.trackingMouse = true;
				}

				if (hovered != g_uui.closeHovered)
				{
					g_uui.closeHovered = hovered;
					RenderSplashFrame();
				}
				return 0;
			}

			case WM_MOUSELEAVE:
				g_uui.trackingMouse = false;
				if (g_uui.closeHovered)
				{
					g_uui.closeHovered = false;
					RenderSplashFrame();
				}
				return 0;

			case WM_LBUTTONUP:
			{
				POINT pt = {
					static_cast<int>(static_cast<short>(LOWORD(lParam))),
					static_cast<int>(static_cast<short>(HIWORD(lParam)))
				};
				const RECT closeRc = GetCloseButtonClientRect();
				if (PtInRect(&closeRc, pt))
				{
					g_canceled.store(true, std::memory_order_release);
					ShowWindow(hWnd, SW_HIDE);
				}
				return 0;
			}

			case kMsgUpdateState:
				SyncSharedStateToUiThread();
				RenderSplashFrame();
				return 0;

			case kMsgDestroySplash:
				KillTimer(hWnd, kAnimTimerId);
				ShowWindow(hWnd, SW_HIDE);
				DestroyWindow(hWnd);
				return 0;

			case WM_TIMER:
				if (wParam == kAnimTimerId)
				{
					SyncSharedStateToUiThread();

					ULONGLONG now = GetTickCount64();
					float dt = (g_uui.lastTickMs > 0) ? static_cast<float>(now - g_uui.lastTickMs) / 1000.0f : 0.016f;
					if (dt > 0.1f) dt = 0.1f;
					g_uui.lastTickMs = now;

					if (g_uui.indeterminate)
					{
						g_uui.spinAngle += 250.0f * dt;
						if (g_uui.spinAngle >= 360.0f)
						{
							g_uui.spinAngle -= 360.0f;
						}

						g_uui.scanPhase += 0.68f * dt;
						if (g_uui.scanPhase >= 1.0f)
						{
							g_uui.scanPhase -= 1.0f;
						}
					}
					else
					{
						double diff = g_uui.targetProgress - g_uui.displayedProgress;
						if (std::fabs(diff) < 0.15)
						{
							g_uui.displayedProgress = g_uui.targetProgress;
						}
						else
						{
							g_uui.displayedProgress += diff * std::min(1.0, static_cast<double>(dt) * 12.0);
						}
					}

					RenderSplashFrame();
					return 0;
				}
				break;

			case WM_CLOSE:
				g_canceled.store(true, std::memory_order_release);
				ShowWindow(hWnd, SW_HIDE);
				return 0;

			case WM_DESTROY:
				g_publicHwnd.store(nullptr, std::memory_order_release);
				g_uui.rootWindow = nullptr;
				PostQuitMessage(0);
				return 0;

			default:
				if (g_uui.taskbarMsg != 0 && uMsg == g_uui.taskbarMsg)
				{
					if (g_uui.tbList)
					{
						g_uui.tbList->SetProgressState(hWnd, TBPF_INDETERMINATE);
					}
				}
				break;
		}

		return DefWindowProcW(hWnd, uMsg, wParam, lParam);
	}

	void UI_RegisterClass()
	{
		static bool registered = false;
		if (registered)
		{
			return;
		}

		WNDCLASSEXW wndClass = {};
		wndClass.cbSize = sizeof(wndClass);
		wndClass.style = CS_HREDRAW | CS_VREDRAW;
		wndClass.lpfnWndProc = UI_WndProc;
		wndClass.hInstance = GetModuleHandleW(nullptr);
		wndClass.hIcon = LoadIconW(wndClass.hInstance, MAKEINTRESOURCEW(IDI_ICON1));
		wndClass.hIconSm = LoadIconW(wndClass.hInstance, MAKEINTRESOURCEW(IDI_ICON1));
		wndClass.hCursor = LoadCursorW(nullptr, IDC_ARROW);
		wndClass.lpszClassName = L"DFiveAAASplash";

		if (RegisterClassExW(&wndClass))
		{
			registered = true;
		}
	}

	void SplashUiThreadMain(std::shared_ptr<ReadySignal> readySignal)
	{
		const HRESULT hrCom = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

		if (IsWindows7OrGreater())
		{
			CoCreateInstance(CLSID_TaskbarList, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&g_uui.tbList));
		}

		// Per-monitor DPI scale detection
		if (IsWindows8Point1OrGreater())
		{
			HMODULE shCore = LoadLibraryW(L"shcore.dll");
			if (shCore)
			{
				auto getDpiForMonitor = reinterpret_cast<decltype(&::GetDpiForMonitor)>(GetProcAddress(shCore, "GetDpiForMonitor"));
				if (getDpiForMonitor)
				{
					UINT dpiX = 96, dpiY = 96;
					POINT pt = { 1, 1 };
					HMONITOR monitor = MonitorFromPoint(pt, MONITOR_DEFAULTTONEAREST);
					if (SUCCEEDED(getDpiForMonitor(monitor, MDT_EFFECTIVE_DPI, &dpiX, &dpiY)))
					{
						g_dpi.SetScale(dpiX, dpiY);
					}
				}
				FreeLibrary(shCore);
			}
		}

		if (!g_uui.gdiplusStarted)
		{
			Gdiplus::GdiplusStartupInput startupInput;
			if (Gdiplus::GdiplusStartup(&g_uui.gdiplusToken, &startupInput, nullptr) == Gdiplus::Ok)
			{
				g_uui.gdiplusStarted = true;
			}
		}

		if (g_uui.gdiplusStarted)
		{
			g_uui.logoBitmap = LoadEmbeddedPngBitmap(IDM_BACKDROP);
			g_uui.cityBitmap = LoadEmbeddedPngBitmap(IDM_CITY_BG);
		}

		UI_RegisterClass();

		const int capW = g_dpi.ScaleX(kSplashLogicalW);
		const int capH = g_dpi.ScaleY(kSplashLogicalH);
		const int padX = g_dpi.ScaleX(kShadowPadX);
		const int padTop = g_dpi.ScaleY(kShadowPadTop);
		const int padBottom = g_dpi.ScaleY(kShadowPadBottom);
		const int surfW = capW + padX * 2;
		const int surfH = capH + padTop + padBottom;

		RECT workArea = { 0, 0, GetSystemMetrics(SM_CXSCREEN), GetSystemMetrics(SM_CYSCREEN) };
		SystemParametersInfoW(SPI_GETWORKAREA, 0, &workArea, 0);

		const int posX = workArea.left + ((workArea.right - workArea.left) - surfW) / 2;
		const int posY = workArea.top + ((workArea.bottom - workArea.top) - surfH) / 2;

		g_uui.indeterminate = true;
		g_uui.targetProgress = -1.0;
		g_uui.displayedProgress = 0.0;
		g_uui.spinAngle = -90.0f;
		g_uui.scanPhase = 0.0f;
		g_uui.lastTickMs = GetTickCount64();
		g_uui.closeHovered = false;
		g_uui.trackingMouse = false;
		SyncSharedStateToUiThread();

		// IMPORTANT: Do NOT set WS_EX_TOPMOST so the splash never covers other apps or pops over fullscreen/borderless games.
		// Show with SW_SHOWNOACTIVATE so it never steals focus from active windows/games.
		g_uui.rootWindow = CreateWindowExW(
			WS_EX_LAYERED,
			L"DFiveAAASplash",
			L"Dual Fate",
			WS_POPUP,
			posX,
			posY,
			surfW,
			surfH,
			nullptr,
			nullptr,
			GetModuleHandleW(nullptr),
			nullptr);

		g_uui.taskbarMsg = RegisterWindowMessageW(L"TaskbarButtonCreated");
		g_publicHwnd.store(g_uui.rootWindow, std::memory_order_release);

		if (g_uui.rootWindow)
		{
			RenderSplashFrame();
			ShowWindow(g_uui.rootWindow, SW_SHOWNOACTIVATE);
			SetTimer(g_uui.rootWindow, kAnimTimerId, kAnimIntervalMs, nullptr);
		}

		if (readySignal)
		{
			{
				std::lock_guard<std::mutex> lock(readySignal->mutex);
				readySignal->ready = true;
			}
			readySignal->cv.notify_all();
		}

		if (g_uui.rootWindow)
		{
			MSG msg;
			while (GetMessageW(&msg, nullptr, 0, 0) > 0)
			{
				TranslateMessage(&msg);
				DispatchMessageW(&msg);
			}
		}

		g_publicHwnd.store(nullptr, std::memory_order_release);
		g_uui.rootWindow = nullptr;

		if (g_uui.tbList)
		{
			g_uui.tbList->Release();
			g_uui.tbList = nullptr;
		}

		g_uui.logoBitmap.reset();
		g_uui.cityBitmap.reset();
		ReleaseSurface();

		if (g_uui.gdiplusStarted)
		{
			Gdiplus::GdiplusShutdown(g_uui.gdiplusToken);
			g_uui.gdiplusToken = 0;
			g_uui.gdiplusStarted = false;
		}

		if (SUCCEEDED(hrCom))
		{
			CoUninitialize();
		}
	}
}

HWND UI_GetWindowHandle()
{
	return g_publicHwnd.load(std::memory_order_acquire);
}

std::unique_ptr<TenUIBase> UI_InitTen()
{
	return std::make_unique<TenUIBase>();
}

void UI_DestroyTen()
{
}

void UI_DoCreation(bool /*safeMode*/)
{
	std::lock_guard<std::mutex> lifecycleLock(g_lifecycleMutex);

	// Tear down any previous splash thread cleanly first
	if (g_uiThread.joinable())
	{
		HWND prevHwnd = g_publicHwnd.load(std::memory_order_acquire);
		if (prevHwnd)
		{
			PostMessageW(prevHwnd, kMsgDestroySplash, 0, 0);
		}
		if (g_uiThread.get_id() != std::this_thread::get_id())
		{
			g_uiThread.join();
		}
	}

	g_canceled.store(false, std::memory_order_release);
	{
		std::lock_guard<std::mutex> lock(g_shared.mutex);
		g_shared.titleText = L"\u0110ang kh\u1EDFi \u0111\u1ED9ng Dual Fate...";
		g_shared.subtitleText.clear();
		g_shared.targetProgress = -1.0;
		g_shared.indeterminate = true;
		g_shared.dirty = true;
	}

	auto readySignal = std::make_shared<ReadySignal>();
	g_uiThread = std::thread(SplashUiThreadMain, readySignal);

	std::unique_lock<std::mutex> readyLock(readySignal->mutex);
	readySignal->cv.wait_for(readyLock, std::chrono::seconds(3), [&]() { return readySignal->ready; });
}

void UI_DoDestruction()
{
	static HostSharedData<CfxState> initState("CfxInitState");
	AllowSetForegroundWindow((initState->gamePid) ? initState->gamePid : GetCurrentProcessId());

	std::lock_guard<std::mutex> lifecycleLock(g_lifecycleMutex);

	HWND hwnd = g_publicHwnd.load(std::memory_order_acquire);
	if (hwnd)
	{
		PostMessageW(hwnd, kMsgDestroySplash, 0, 0);
	}

	if (g_uiThread.joinable() && g_uiThread.get_id() != std::this_thread::get_id())
	{
		g_uiThread.join();
	}
}

void UI_UpdateText(int textControl, const wchar_t* text)
{
	std::wstring localized = LocalizeStatusText(text);

	{
		std::lock_guard<std::mutex> lock(g_shared.mutex);
		if (textControl == 0)
		{
			g_shared.titleText = std::move(localized);
		}
		else
		{
			g_shared.subtitleText = std::move(localized);
		}
		g_shared.dirty = true;
	}

	HWND hwnd = g_publicHwnd.load(std::memory_order_acquire);
	if (hwnd)
	{
		PostMessageW(hwnd, kMsgUpdateState, 0, 0);
	}
}

void UI_UpdateProgress(double percentage)
{
	{
		std::lock_guard<std::mutex> lock(g_shared.mutex);
		if (percentage <= 0.0 || percentage >= 100.0)
		{
			g_shared.indeterminate = true;
			g_shared.targetProgress = -1.0;
		}
		else
		{
			g_shared.indeterminate = false;
			g_shared.targetProgress = percentage;
		}
		g_shared.dirty = true;
	}

	HWND hwnd = g_publicHwnd.load(std::memory_order_acquire);
	if (hwnd)
	{
		PostMessageW(hwnd, kMsgUpdateState, 0, 0);
	}
}

bool UI_IsCanceled()
{
	return g_canceled.load(std::memory_order_acquire);
}

void UI_DisplayError(const wchar_t* error)
{
	static TASKDIALOGCONFIG taskDialogConfig = { 0 };
	taskDialogConfig.cbSize = sizeof(taskDialogConfig);
	taskDialogConfig.hInstance = GetModuleHandleW(nullptr);
	taskDialogConfig.dwFlags = TDF_ENABLE_HYPERLINKS | TDF_SIZE_TO_CONTENT;
	taskDialogConfig.dwCommonButtons = TDCBF_CLOSE_BUTTON;
#ifdef GTA_FIVE
	taskDialogConfig.pszWindowTitle = L"L\u1ED7i kh\u1EDFi ch\u1EA1y Dual Fate";
#else
	taskDialogConfig.pszWindowTitle = L"Error updating " PRODUCT_NAME;
#endif
	taskDialogConfig.pszMainIcon = TD_ERROR_ICON;
	taskDialogConfig.pszMainInstruction = nullptr;
	taskDialogConfig.pszContent = error;

	TaskDialogIndirect(&taskDialogConfig, nullptr, nullptr, nullptr);
}
#endif
