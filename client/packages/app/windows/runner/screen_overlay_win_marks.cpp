#include "screen_overlay_win_marks.h"

#include "screen_overlay_win_stamps.h"

#include <algorithm>

namespace slimm_overlay {
namespace {

constexpr double kNoteRadius = 6;
constexpr double kNotePad = 8;
constexpr double kNoteMaxWidth = 260;

Gdiplus::Color ColorOf(uint32_t argb, double alpha) {
  double a = alpha * static_cast<double>((argb >> 24) & 0xFF);
  return Gdiplus::Color(static_cast<BYTE>(std::clamp(a, 0.0, 255.0)),
                        static_cast<BYTE>((argb >> 16) & 0xFF),
                        static_cast<BYTE>((argb >> 8) & 0xFF),
                        static_cast<BYTE>(argb & 0xFF));
}

void DrawStroke(Gdiplus::Graphics& g, const Shape& s, double w, double h, double scale) {
  if (s.points.size() < 4) return;
  Gdiplus::Pen pen(ColorOf(s.argb, s.alpha), static_cast<Gdiplus::REAL>(s.width * scale));
  pen.SetLineCap(Gdiplus::LineCapRound, Gdiplus::LineCapRound, Gdiplus::DashCapRound);
  pen.SetLineJoin(Gdiplus::LineJoinRound);
  std::vector<Gdiplus::PointF> pts;
  for (size_t i = 0; i + 1 < s.points.size(); i += 2) {
    pts.emplace_back(static_cast<Gdiplus::REAL>(s.points[i] * w),
                     static_cast<Gdiplus::REAL>(s.points[i + 1] * h));
  }
  g.DrawLines(&pen, pts.data(), static_cast<INT>(pts.size()));
}

void DrawEllipse(Gdiplus::Graphics& g, const Shape& s, double w, double h, double scale) {
  if (s.points.size() != 4) return;
  double x0 = std::min(s.points[0], s.points[2]) * w;
  double x1 = std::max(s.points[0], s.points[2]) * w;
  double y0 = std::min(s.points[1], s.points[3]) * h;
  double y1 = std::max(s.points[1], s.points[3]) * h;
  if (x1 - x0 < 1 || y1 - y0 < 1) return;
  Gdiplus::Pen pen(ColorOf(s.argb, s.alpha), static_cast<Gdiplus::REAL>(s.width * scale));
  g.DrawEllipse(&pen, static_cast<Gdiplus::REAL>(x0), static_cast<Gdiplus::REAL>(y0),
                static_cast<Gdiplus::REAL>(x1 - x0), static_cast<Gdiplus::REAL>(y1 - y0));
}

void AddRoundedRect(Gdiplus::GraphicsPath& path, double x, double y, double w,
                    double h, double r) {
  const Gdiplus::REAL d = static_cast<Gdiplus::REAL>(r * 2);
  const Gdiplus::REAL fx = static_cast<Gdiplus::REAL>(x);
  const Gdiplus::REAL fy = static_cast<Gdiplus::REAL>(y);
  const Gdiplus::REAL fw = static_cast<Gdiplus::REAL>(w);
  const Gdiplus::REAL fh = static_cast<Gdiplus::REAL>(h);
  path.AddArc(fx, fy, d, d, 180, 90);
  path.AddArc(fx + fw - d, fy, d, d, 270, 90);
  path.AddArc(fx + fw - d, fy + fh - d, d, d, 0, 90);
  path.AddArc(fx, fy + fh - d, d, d, 90, 90);
  path.CloseFigure();
}

void DrawNote(Gdiplus::Graphics& g, const Shape& s, double w, double h, double scale) {
  if (s.points.size() != 2 || s.text.empty()) return;
  Gdiplus::FontFamily family(L"Segoe UI");
  Gdiplus::Font font(&family, static_cast<Gdiplus::REAL>(13 * scale), Gdiplus::FontStyleRegular, Gdiplus::UnitPixel);
  Gdiplus::RectF limit(0, 0, static_cast<Gdiplus::REAL>(kNoteMaxWidth * scale), 0);
  Gdiplus::RectF bounds;
  g.MeasureString(s.text.c_str(), -1, &font, limit, &bounds);
  double bw = bounds.Width + 2 * kNotePad * scale;
  double bh = bounds.Height + 2 * kNotePad * scale;
  double x = std::max(0.0, std::min(s.points[0] * w, w - bw));
  double y = std::max(0.0, std::min(s.points[1] * h, h - bh));
  Gdiplus::GraphicsPath path;
  AddRoundedRect(path, x, y, bw, bh, kNoteRadius * scale);
  Gdiplus::SolidBrush fill(ColorOf(s.argb, s.alpha));
  g.FillPath(&fill, &path);
  Gdiplus::SolidBrush ink(ColorOf(0xFF1A1A1A, s.alpha));
  Gdiplus::RectF at(static_cast<Gdiplus::REAL>(x + kNotePad * scale),
                    static_cast<Gdiplus::REAL>(y + kNotePad * scale),
                    static_cast<Gdiplus::REAL>(kNoteMaxWidth * scale), 0);
  g.DrawString(s.text.c_str(), -1, &font, at, nullptr, &ink);
}

}  // namespace

void DrawShapes(Gdiplus::Graphics& g, const std::vector<Shape>& shapes, int width,
                int height, double scale) {
  for (const Shape& s : shapes) {
    switch (s.kind) {
      case Shape::Kind::kStroke: DrawStroke(g, s, width, height, scale); break;
      case Shape::Kind::kEllipse: DrawEllipse(g, s, width, height, scale); break;
      case Shape::Kind::kNote: DrawNote(g, s, width, height, scale); break;
      case Shape::Kind::kStamp: DrawStamp(g, s, width, height); break;
    }
  }
}

}  // namespace slimm_overlay
