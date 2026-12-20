/*
 * This file is part of the Cfx project - https://cfx.re/
 *
 * See LICENSE in the root of the source tree for information
 * regarding licensing.
 */

#include "StdInc.h"
#include <CommCtrl.h>
#include <algorithm>
#include <cmath>
#include <cwctype>
#include <memory>
#include <string>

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
	constexpr int kCapsuleLogicalW = 540;
	constexpr int kCapsuleLogicalH = 108;
	constexpr int kShadowPadX = 24;
	constexpr int kShadowPadTop = 16;
	constexpr int kShadowPadBottom = 30;
	constexpr UINT_PTR kAnimTimerId = 1;
	constexpr UINT kAnimIntervalMs = 16; // ~60 FPS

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

	struct SplashState
	{
		HWND rootWindow = nullptr;
		UINT taskbarMsg = 0;
		bool canceled = false;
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

		std::wstring titleText;
		std::wstring subtitleText;

		double targetProgress = -1.0;
		double displayedProgress = 0.0;
		bool indeterminate = true;
		float spinAngle = -90.0f;
		ULONGLONG lastTickMs = 0;
	} g_uui;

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

	void BuildCapsulePath(Gdiplus::GraphicsPath& path, float x, float y, float w, float h)
	{
		float d = (h < w) ? h : w;
		path.Reset();
		path.AddArc(x, y, d, d, 90.0f, 180.0f);
		path.AddArc(x + w - d, y, d, d, 270.0f, 180.0f);
		path.CloseFigure();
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

	void RenderCapsuleFrame()
	{
		if (!g_uui.rootWindow || !g_uui.gdiplusStarted)
		{
			return;
		}

		const float s = g_dpi.Scale();
		const int capW = g_dpi.ScaleX(kCapsuleLogicalW);
		const int capH = g_dpi.ScaleY(kCapsuleLogicalH);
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

		// 1. Soft bottom drop shadow (layered translucent capsules)
		struct ShadowLayer
		{
			float dy;
			float inflate;
			BYTE alpha;
		};
		const ShadowLayer shadows[] = {
			{ 13.0f, 8.0f, 10 },
			{ 10.0f, 5.5f, 15 },
			{ 7.5f,  3.5f, 22 },
			{ 5.0f,  1.8f, 30 },
			{ 2.5f,  0.5f, 36 },
		};
		for (const auto& sh : shadows)
		{
			Gdiplus::GraphicsPath sp;
			BuildCapsulePath(
				sp,
				cx - sh.inflate * s,
				cy + sh.dy * s - sh.inflate * 0.35f * s,
				cw + sh.inflate * 2.0f * s,
				ch + sh.inflate * 0.75f * s);
			Gdiplus::SolidBrush sb(Gdiplus::Color(sh.alpha, 2, 4, 10));
			g.FillPath(&sb, &sp);
		}

		// 2. Capsule clipping region
		Gdiplus::GraphicsPath capsulePath;
		BuildCapsulePath(capsulePath, cx, cy, cw, ch);

		Gdiplus::GraphicsState clipState = g.Save();
		g.SetClip(&capsulePath, Gdiplus::CombineModeReplace);

		// Base frosted dark glass fill: rgba(14, 18, 26, 0.86) -> alpha 220
		{
			Gdiplus::SolidBrush baseBrush(Gdiplus::Color(220, 14, 18, 26));
			g.FillRectangle(&baseBrush, cx, cy, cw, ch);
		}

		// Right-side Los Santos sunset artwork (~46% width)
		if (g_uui.cityBitmap)
		{
			const float imgAreaX = cx + cw * 0.50f;
			const float imgAreaW = cw * 0.50f;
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
				cropY = (srcH - cropH) * 0.5f;
			}

			g.DrawImage(
				g_uui.cityBitmap.get(),
				Gdiplus::RectF(imgAreaX, cy, imgAreaW, imgAreaH),
				cropX, cropY, cropW, cropH,
				Gdiplus::UnitPixel);
		}

		// Feathered Diagonal Gradient Blend (~20 deg) from solid dark glass (52%) -> transparent (74%)
		{
			Gdiplus::PointF gradStart(cx + cw * 0.50f, cy + ch * 0.14f);
			Gdiplus::PointF gradEnd(cx + cw * 0.76f, cy + ch * 0.55f);

			Gdiplus::LinearGradientBrush diagBrush(
				gradStart,
				gradEnd,
				Gdiplus::Color(255, 14, 18, 26),
				Gdiplus::Color(0, 14, 18, 26));
			diagBrush.SetWrapMode(Gdiplus::WrapModeTileFlipX);

			Gdiplus::Color diagColors[4] = {
				Gdiplus::Color(255, 14, 18, 26),
				Gdiplus::Color(248, 14, 18, 26),
				Gdiplus::Color(125, 14, 18, 26),
				Gdiplus::Color(0, 14, 18, 26)
			};
			Gdiplus::REAL diagPos[4] = { 0.0f, 0.25f, 0.62f, 1.0f };
			diagBrush.SetInterpolationColors(diagColors, diagPos, 4);

			// Solid fill to the left of the blend to keep left glass uniform
			Gdiplus::SolidBrush leftFadeSeal(Gdiplus::Color(220, 14, 18, 26));
			g.FillRectangle(&leftFadeSeal, cx, cy, cw * 0.51f, ch);

			// Diagonal feathered transition over right side
			g.FillRectangle(&diagBrush, cx + cw * 0.48f, cy, cw * 0.52f, ch);
		}

		// Soft right-edge dark vignette (transparent -> rgba(10, 14, 22, 0.80)) for crisp % contrast
		{
			Gdiplus::LinearGradientBrush rightVig(
				Gdiplus::PointF(cx + cw * 0.73f, cy),
				Gdiplus::PointF(cx + cw, cy),
				Gdiplus::Color(0, 10, 14, 22),
				Gdiplus::Color(204, 10, 14, 22));
			g.FillRectangle(&rightVig, cx + cw * 0.73f, cy, cw * 0.27f, ch);
		}

		// Subtle top frosted glass sheen
		{
			Gdiplus::LinearGradientBrush sheen(
				Gdiplus::PointF(cx, cy),
				Gdiplus::PointF(cx, cy + ch * 0.48f),
				Gdiplus::Color(18, 255, 255, 255),
				Gdiplus::Color(0, 255, 255, 255));
			g.FillRectangle(&sheen, cx, cy, cw, ch * 0.48f);
		}

		g.Restore(clipState);

		// 3. Outer ultra-thin hairline border: 1px rgba(255, 255, 255, 0.16)
		{
			Gdiplus::GraphicsPath borderPath;
			BuildCapsulePath(borderPath, cx + 0.5f * s, cy + 0.5f * s, cw - 1.0f * s, ch - 1.0f * s);
			Gdiplus::Pen borderPen(Gdiplus::Color(41, 255, 255, 255), 1.0f * s);
			g.DrawPath(&borderPen, &borderPath);
		}

		// 4. Left: Circular Progress Ring (64px diameter, 4px stroke, LineCapRound) + DFive Logo
		{
			const float ringDia = 64.0f * s;
			const float ringX = cx + 24.0f * s;
			const float ringY = cy + (ch - ringDia) * 0.5f;
			const Gdiplus::RectF ringRect(ringX, ringY, ringDia, ringDia);

			// Subtle inner glass disc behind logo
			Gdiplus::SolidBrush innerDisc(Gdiplus::Color(90, 8, 11, 18));
			g.FillEllipse(&innerDisc, ringRect);

			// Track ring: rgba(255, 255, 255, 0.10)
			Gdiplus::Pen trackPen(Gdiplus::Color(26, 255, 255, 255), 4.0f * s);
			g.DrawEllipse(&trackPen, ringRect);

			// Active progress arc (determinate or smooth 30% spinning indeterminate)
			float startAngle = -90.0f;
			float sweepAngle = 108.0f;
			if (!g_uui.indeterminate)
			{
				double clamped = (g_uui.displayedProgress < 0.0) ? 0.0 : ((g_uui.displayedProgress > 100.0) ? 100.0 : g_uui.displayedProgress);
				startAngle = -90.0f;
				sweepAngle = static_cast<float>(clamped * 3.6);
				if (sweepAngle < 4.0f)
				{
					sweepAngle = 4.0f;
				}
			}
			else
			{
				startAngle = g_uui.spinAngle;
				sweepAngle = 108.0f; // 30% of 360 deg
			}

			// Soft outer orange glow around active arc
			Gdiplus::Pen glowOuter(Gdiplus::Color(30, 255, 112, 0), 10.0f * s);
			glowOuter.SetStartCap(Gdiplus::LineCapRound);
			glowOuter.SetEndCap(Gdiplus::LineCapRound);
			g.DrawArc(&glowOuter, ringRect, startAngle, sweepAngle);

			Gdiplus::Pen glowInner(Gdiplus::Color(70, 255, 152, 48), 6.5f * s);
			glowInner.SetStartCap(Gdiplus::LineCapRound);
			glowInner.SetEndCap(Gdiplus::LineCapRound);
			g.DrawArc(&glowInner, ringRect, startAngle, sweepAngle);

			// Crisp gradient orange arc (#FF6A00 -> #FFB84D)
			Gdiplus::LinearGradientBrush arcGrad(
				Gdiplus::PointF(ringX, ringY),
				Gdiplus::PointF(ringX + ringDia, ringY + ringDia),
				Gdiplus::Color(255, 255, 106, 0),
				Gdiplus::Color(255, 255, 184, 77));
			Gdiplus::Pen arcPen(&arcGrad, 4.0f * s);
			arcPen.SetStartCap(Gdiplus::LineCapRound);
			arcPen.SetEndCap(Gdiplus::LineCapRound);
			g.DrawArc(&arcPen, ringRect, startAngle, sweepAngle);

			// Centered transparent DFive logo inside the ring
			if (g_uui.logoBitmap)
			{
				const float logoSize = 38.0f * s;
				const float logoX = ringX + (ringDia - logoSize) * 0.5f;
				const float logoY = ringY + (ringDia - logoSize) * 0.5f;
				g.DrawImage(g_uui.logoBitmap.get(), logoX, logoY, logoSize, logoSize);
			}
		}

		// 5. Center: "DUAL FATE" + "• GUARD" green pill + Vietnamese status text
		{
			const float textLeft = cx + 104.0f * s;
			const float textMaxW = 318.0f * s;

			Gdiplus::FontFamily segoe(L"Segoe UI");
			Gdiplus::Font titleFont(&segoe, 15.5f * s, Gdiplus::FontStyleBold, Gdiplus::UnitPixel);
			Gdiplus::Font pillFont(&segoe, 9.5f * s, Gdiplus::FontStyleBold, Gdiplus::UnitPixel);
			Gdiplus::Font statusFont(&segoe, 13.0f * s, Gdiplus::FontStyleRegular, Gdiplus::UnitPixel);

			const wchar_t* brandTitle = L"DUAL FATE";
			Gdiplus::RectF titleBounds;
			Gdiplus::StringFormat tightFmt(Gdiplus::StringFormat::GenericTypographic());
			tightFmt.SetFormatFlags(Gdiplus::StringFormatFlagsMeasureTrailingSpaces | Gdiplus::StringFormatFlagsNoWrap);
			g.MeasureString(brandTitle, -1, &titleFont, Gdiplus::PointF(textLeft, cy + 28.0f * s), &tightFmt, &titleBounds);

			// Draw "DUAL FATE"
			Gdiplus::SolidBrush titleBrush(Gdiplus::Color(250, 248, 250, 252));
			g.DrawString(brandTitle, -1, &titleFont, Gdiplus::PointF(textLeft, cy + 28.0f * s), &tightFmt, &titleBrush);

			// Draw "• GUARD" compact translucent green pill right next to title
			const float pillX = textLeft + titleBounds.Width + 10.0f * s;
			const float pillH = 20.0f * s;
			const float pillW = 66.0f * s;
			const float pillY = cy + 27.5f * s + (titleBounds.Height - pillH) * 0.5f;

			Gdiplus::GraphicsPath pillPath;
			BuildCapsulePath(pillPath, pillX, pillY, pillW, pillH);

			Gdiplus::SolidBrush pillFill(Gdiplus::Color(42, 34, 197, 94));
			g.FillPath(&pillFill, &pillPath);

			Gdiplus::Pen pillBorder(Gdiplus::Color(108, 74, 222, 128), 1.0f * s);
			g.DrawPath(&pillBorder, &pillPath);

			// Green status dot inside pill
			const float dotD = 5.5f * s;
			Gdiplus::SolidBrush dotBrush(Gdiplus::Color(255, 74, 222, 128));
			g.FillEllipse(&dotBrush, pillX + 9.0f * s, pillY + (pillH - dotD) * 0.5f, dotD, dotD);

			// "GUARD" label
			Gdiplus::SolidBrush guardBrush(Gdiplus::Color(245, 134, 239, 172));
			Gdiplus::StringFormat pillStrFmt(Gdiplus::StringFormat::GenericTypographic());
			pillStrFmt.SetLineAlignment(Gdiplus::StringAlignmentCenter);
			pillStrFmt.SetFormatFlags(Gdiplus::StringFormatFlagsNoWrap);
			g.DrawString(
				L"GUARD",
				-1,
				&pillFont,
				Gdiplus::RectF(pillX + 18.0f * s, pillY, pillW - 20.0f * s, pillH),
				&pillStrFmt,
				&guardBrush);

			// Bottom row: Vietnamese status line (#CBD5E1) with ellipsis clipping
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
				Gdiplus::RectF(textLeft, cy + 56.0f * s, textMaxW, 24.0f * s),
				&statusFmt,
				&statusBrush);
		}

		// 6. Right: Warm Orange Percentage (#FF9E44)
		if (!g_uui.indeterminate)
		{
			int pctInt = static_cast<int>(std::lround(g_uui.displayedProgress));
			if (pctInt < 0) pctInt = 0;
			if (pctInt > 100) pctInt = 100;

			wchar_t pctBuf[16] = {};
			swprintf_s(pctBuf, L"%d%%", pctInt);

			Gdiplus::FontFamily segoe(L"Segoe UI");
			Gdiplus::Font pctFont(&segoe, 21.0f * s, Gdiplus::FontStyleBold, Gdiplus::UnitPixel);

			Gdiplus::StringFormat pctFmt;
			pctFmt.SetAlignment(Gdiplus::StringAlignmentFar);
			pctFmt.SetLineAlignment(Gdiplus::StringAlignmentCenter);
			pctFmt.SetFormatFlags(Gdiplus::StringFormatFlagsNoWrap);

			Gdiplus::RectF pctRect(cx + cw - 108.0f * s, cy, 82.0f * s, ch);

			// Subtle dark drop shadow behind percentage text for readability on bright sunset
			Gdiplus::SolidBrush pctShadow(Gdiplus::Color(150, 0, 0, 0));
			Gdiplus::RectF shadowRect = pctRect;
			shadowRect.Offset(0.0f, 1.5f * s);
			g.DrawString(pctBuf, -1, &pctFont, shadowRect, &pctFmt, &pctShadow);

			// Warm orange #FF9E44
			Gdiplus::SolidBrush pctBrush(Gdiplus::Color(255, 255, 158, 68));
			g.DrawString(pctBuf, -1, &pctFont, pctRect, &pctFmt, &pctBrush);
		}

		// Present premultiplied alpha frame via UpdateLayeredWindow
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
			case WM_TIMER:
				if (wParam == kAnimTimerId)
				{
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
					}
					else
					{
						// Smoothly ease displayedProgress towards targetProgress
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

					RenderCapsuleFrame();
					return 0;
				}
				break;

			case WM_CLOSE:
				g_uui.canceled = true;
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
		wndClass.lpszClassName = L"DFiveCapsuleSplash";

		if (RegisterClassExW(&wndClass))
		{
			registered = true;
		}
	}
}

HWND UI_GetWindowHandle()
{
	return g_uui.rootWindow;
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
	CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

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
		if (!g_uui.logoBitmap)
		{
			g_uui.logoBitmap = LoadEmbeddedPngBitmap(IDM_BACKDROP);
		}
		if (!g_uui.cityBitmap)
		{
			g_uui.cityBitmap = LoadEmbeddedPngBitmap(IDM_CITY_BG);
		}
	}

	UI_RegisterClass();

	const int capW = g_dpi.ScaleX(kCapsuleLogicalW);
	const int capH = g_dpi.ScaleY(kCapsuleLogicalH);
	const int padX = g_dpi.ScaleX(kShadowPadX);
	const int padTop = g_dpi.ScaleY(kShadowPadTop);
	const int padBottom = g_dpi.ScaleY(kShadowPadBottom);
	const int surfW = capW + padX * 2;
	const int surfH = capH + padTop + padBottom;

	RECT workArea = { 0, 0, GetSystemMetrics(SM_CXSCREEN), GetSystemMetrics(SM_CYSCREEN) };
	SystemParametersInfoW(SPI_GETWORKAREA, 0, &workArea, 0);

	const int posX = workArea.left + ((workArea.right - workArea.left) - surfW) / 2;
	const int posY = workArea.top + ((workArea.bottom - workArea.top) - surfH) / 2;

	g_uui.canceled = false;
	g_uui.indeterminate = true;
	g_uui.targetProgress = -1.0;
	g_uui.displayedProgress = 0.0;
	g_uui.spinAngle = -90.0f;
	g_uui.lastTickMs = GetTickCount64();
	g_uui.titleText = L"\u0110ang kh\u1EDFi \u0111\u1ED9ng Dual Fate...";
	g_uui.subtitleText.clear();

	g_uui.rootWindow = CreateWindowExW(
		WS_EX_LAYERED | WS_EX_TOPMOST | WS_EX_TOOLWINDOW,
		L"DFiveCapsuleSplash",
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

	if (g_uui.rootWindow)
	{
		RenderCapsuleFrame();
		ShowWindow(g_uui.rootWindow, SW_SHOWNOACTIVATE);
		SetTimer(g_uui.rootWindow, kAnimTimerId, kAnimIntervalMs, nullptr);
	}
}

void UI_DoDestruction()
{
	static HostSharedData<CfxState> initState("CfxInitState");
	AllowSetForegroundWindow((initState->gamePid) ? initState->gamePid : GetCurrentProcessId());

	if (g_uui.rootWindow)
	{
		KillTimer(g_uui.rootWindow, kAnimTimerId);
		ShowWindow(g_uui.rootWindow, SW_HIDE);
		DestroyWindow(g_uui.rootWindow);
		g_uui.rootWindow = nullptr;
	}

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
}

void UI_UpdateText(int textControl, const wchar_t* text)
{
	std::wstring localized = LocalizeStatusText(text);

	if (textControl == 0)
	{
		g_uui.titleText = std::move(localized);
	}
	else
	{
		g_uui.subtitleText = std::move(localized);
	}

	RenderCapsuleFrame();
}

void UI_UpdateProgress(double percentage)
{
	if (percentage <= 0.0 || percentage >= 100.0)
	{
		g_uui.indeterminate = true;
		g_uui.targetProgress = -1.0;
	}
	else
	{
		g_uui.indeterminate = false;
		g_uui.targetProgress = percentage;
	}

	if (g_uui.tbList && g_uui.rootWindow)
	{
		if (g_uui.indeterminate)
		{
			g_uui.tbList->SetProgressState(g_uui.rootWindow, TBPF_INDETERMINATE);
		}
		else
		{
			g_uui.tbList->SetProgressState(g_uui.rootWindow, TBPF_NORMAL);
			g_uui.tbList->SetProgressValue(g_uui.rootWindow, static_cast<ULONGLONG>(percentage), 100);
		}
	}

	RenderCapsuleFrame();
}

bool UI_IsCanceled()
{
	return g_uui.canceled;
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
