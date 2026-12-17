// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#ifndef RUNNER_WEB_APP_GEOMETRY_H_
#define RUNNER_WEB_APP_GEOMETRY_H_

#include <cctype>
#include <cmath>
#include <string>

/// The module web app view's pure rules (decision 0149), kept free of Windows
/// headers so test/runner_logic_test.cpp can run them anywhere.
namespace slimm {

/// A rectangle in physical pixels of the window's client area.
struct PixelRect {
  long x = 0;
  long y = 0;
  long width = 0;
  long height = 0;
};

// Logical window pixels to physical ones; both edges are rounded, so neighbours never gap, and a non-finite or negative size is empty.
inline PixelRect ScaleBounds(double x, double y, double width, double height,
                             double ratio) {
  if (!std::isfinite(x) || !std::isfinite(y) || !std::isfinite(width) ||
      !std::isfinite(height) || !std::isfinite(ratio)) {
    return PixelRect{};
  }
  if (ratio <= 0) ratio = 1;
  if (width < 0) width = 0;
  if (height < 0) height = 0;
  const long left = std::lround(x * ratio);
  const long top = std::lround(y * ratio);
  const long right = std::lround((x + width) * ratio);
  const long bottom = std::lround((y + height) * ratio);
  return PixelRect{left, top, right > left ? right - left : 0,
                   bottom > top ? bottom - top : 0};
}

inline std::string Lower(std::string text) {
  for (char& c : text) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
  return text;
}

// "https://host:443/a?b" split into its scheme, authority and the rest, with the fragment dropped; false when it is no absolute http(s) link with a host.
inline bool SplitWebUrl(const std::string& url, std::string* scheme,
                        std::string* authority, std::string* rest) {
  const size_t sep = url.find("://");
  if (sep == std::string::npos) return false;
  const std::string head = Lower(url.substr(0, sep));
  if (head != "http" && head != "https") return false;
  for (char c : url) {
    if (static_cast<unsigned char>(c) <= 0x20 || c == 0x7f) return false;
  }
  const size_t start = sep + 3;
  const size_t end = url.find_first_of("/?#", start);
  const std::string auth =
      url.substr(start, end == std::string::npos ? end : end - start);
  if (auth.empty() || auth.find('@') != std::string::npos) return false;
  if (auth.front() == ':') return false;
  std::string tail = end == std::string::npos ? "" : url.substr(end);
  const size_t hash = tail.find('#');
  if (hash != std::string::npos) tail.resize(hash);
  *scheme = head;
  *authority = Lower(auth);
  *rest = tail;
  return true;
}

// What `open` accepts: an absolute http or https link with a host, no spaces or control characters and no user info.
inline bool IsWebAppUrl(const std::string& url) {
  std::string scheme, authority, rest;
  return SplitWebUrl(url, &scheme, &authority, &rest);
}

// The link without its fragment, with the scheme and host in lower case, a default port dropped and an empty path as "/", so the browser's spelling of a link matches ours.
inline std::string NormalizeWebAppUrl(const std::string& url) {
  std::string scheme, authority, rest;
  if (!SplitWebUrl(url, &scheme, &authority, &rest)) return std::string();
  const std::string port = scheme == "https" ? ":443" : ":80";
  if (authority.size() > port.size() &&
      authority.compare(authority.size() - port.size(), port.size(), port) == 0) {
    authority.resize(authority.size() - port.size());
  }
  if (rest.empty() || rest.front() == '?') rest.insert(0, "/");
  return scheme + "://" + authority + rest;
}

// The one navigation the view allows: the opened link again, with any fragment.
inline bool IsOpenedWebAppUrl(const std::string& opened,
                              const std::string& target) {
  const std::string want = NormalizeWebAppUrl(opened);
  return !want.empty() && want == NormalizeWebAppUrl(target);
}

}  // namespace slimm

#endif  // RUNNER_WEB_APP_GEOMETRY_H_
