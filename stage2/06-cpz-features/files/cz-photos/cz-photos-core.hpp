#ifndef CZ_PHOTOS_CORE_HPP
#define CZ_PHOTOS_CORE_HPP

// cz-photos core: everything the gallery does that is not drawing or key reading.
//
// Split out so it can be tested on an ordinary host: the JPEG decode runs
// against libjpeg (already in the image as libjpeg62-turbo, pulled in by
// rpicam-apps), the listing is plain std::filesystem, and neither needs a
// framebuffer, a keypad or root.
//
// libjpeg rather than a hand-written decoder: rpicam-still writes baseline
// JPEGs at 1640x1232, and a correct JPEG decoder is a large piece of code to
// own for a viewer. libjpeg's DCT scaling (scale_num/scale_denom) also decodes
// straight to roughly panel size, so a 1.6 MP photo never has to be expanded
// to 8 MB of RGB in RAM on a 512 MB board.

#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <ctime>
#include <filesystem>
#include <string>
#include <vector>

#include <csetjmp>
#include <sys/stat.h>
#include <unistd.h>

#include <jpeglib.h>

namespace czphotos {

namespace fs = std::filesystem;

struct Entry {
    std::string name;
    std::string path;
    long long size = 0;
    std::time_t mtime = 0;
};

// Decode errors have to come back as values: libjpeg's default error handler
// calls exit() on a corrupt file, which would kill the gallery instead of
// moving on to the next photo. This installs one that longjmps back.
struct ErrorManager {
    struct jpeg_error_mgr base;
    jmp_buf jump;
};

void on_error(j_common_ptr info)
{
    ErrorManager *self = reinterpret_cast<ErrorManager *>(info->err);
    longjmp(self->jump, 1);
}

inline std::string home_directory()
{
    const char *home = std::getenv("HOME");
    return home && *home ? std::string(home) : std::string("/root");
}

inline std::string photo_directory()
{
    const char *dir = std::getenv("CZ_PHOTOS_DIR");
    if (dir && *dir)
        return std::string(dir);
    return home_directory() + "/Pictures/czminicam";
}

inline bool is_photo_name(const std::string &name)
{
    // Lowercased extension compare: rpicam writes .jpg, but a card copied off
    // a phone can carry .JPG, and hiding those would look like lost photos.
    std::string lower;
    for (char c : name)
        lower.push_back(static_cast<char>(c >= 'A' && c <= 'Z' ? c - 'A' + 'a' : c));
    return lower.size() > 4 && (lower.compare(lower.size() - 4, 4, ".jpg") == 0 ||
                                lower.compare(lower.size() - 5, 5, ".jpeg") == 0 ||
                                lower.compare(lower.size() - 4, 4, ".png") == 0);
}

inline std::vector<Entry> list_photos(const std::string &dir)
{
    std::vector<Entry> out;
    std::error_code ec;
    fs::directory_iterator it(dir, ec);
    if (ec)
        return out;
    for (const auto &item : it) {
        std::error_code sec;
        if (!item.is_regular_file(sec) || sec)
            continue;
        Entry e;
        e.name = item.path().filename().string();
        e.path = item.path().string();
        if (!is_photo_name(e.name))
            continue;
        struct stat st {};
        if (::stat(e.path.c_str(), &st) == 0) {
            e.size = static_cast<long long>(st.st_size);
            e.mtime = st.st_mtime;
        }
        out.push_back(e);
    }
    // Newest first: the gallery opens on the photo just taken.
    std::sort(out.begin(), out.end(), [](const Entry &a, const Entry &b) {
        if (a.mtime != b.mtime)
            return a.mtime > b.mtime;
        return a.name > b.name;
    });
    return out;
}

// Smallest power-of-two DCT reduction that still leaves the image at least as
// large as the area it is drawn into, so scaling stays a downsample.
inline int decode_denom(int width, int height, int target_w, int target_h)
{
    for (int denom = 8; denom > 1; denom /= 2) {
        if (width / denom >= target_w && height / denom >= target_h)
            return denom;
    }
    return 1;
}

inline uint16_t rgb_to_565(int r, int g, int b)
{
    return static_cast<uint16_t>(((r & 0xF8) << 8) | ((g & 0xFC) << 3) | (b >> 3));
}

// Decode to RGB565 at roughly target_w x target_h. Returns false and fills err
// on any failure, including a file that is not a JPEG at all (PNG included).
inline bool decode_jpeg(const std::string &path, int target_w, int target_h,
                        std::vector<uint16_t> &out, int &width, int &height,
                        std::string &err)
{
    out.clear();
    width = height = 0;
    FILE *file = std::fopen(path.c_str(), "rb");
    if (!file) {
        err = "open: " + std::string(std::strerror(errno));
        return false;
    }
    struct jpeg_decompress_struct cinfo {};
    ErrorManager jerr {};
    cinfo.err = jpeg_std_error(&jerr.base);
    jerr.base.error_exit = on_error;
    if (setjmp(jerr.jump)) {
        jpeg_destroy_decompress(&cinfo);
        std::fclose(file);
        err = "not a readable JPEG";
        return false;
    }
    jpeg_create_decompress(&cinfo);
    jpeg_stdio_src(&cinfo, file);
    jpeg_read_header(&cinfo, TRUE);
    int denom = decode_denom(cinfo.image_width, cinfo.image_height,
                             target_w, target_h);
    cinfo.scale_num = 1;
    cinfo.scale_denom = denom;
    cinfo.out_color_space = JCS_RGB;
    jpeg_start_decompress(&cinfo);
    width = static_cast<int>(cinfo.output_width);
    height = static_cast<int>(cinfo.output_height);
    out.resize(static_cast<size_t>(width) * height);
    std::vector<uint8_t> row(static_cast<size_t>(cinfo.output_width) * 3);
    while (cinfo.output_scanline < cinfo.output_height) {
        uint8_t *rows[1] = {row.data()};
        jpeg_read_scanlines(&cinfo, rows, 1);
        uint16_t *dst = out.data() + static_cast<size_t>(cinfo.output_scanline - 1) * width;
        for (int x = 0; x < width; ++x)
            dst[x] = rgb_to_565(row[x * 3], row[x * 3 + 1], row[x * 3 + 2]);
    }
    jpeg_finish_decompress(&cinfo);
    jpeg_destroy_decompress(&cinfo);
    std::fclose(file);
    return true;
}

// Letterbox geometry for drawing a sw x sh image inside a box of w x h, with
// the aspect ratio preserved.
inline void fit_geometry(int sw, int sh, int w, int h, int &draw_w, int &draw_h,
                         int &ox, int &oy)
{
    draw_w = draw_h = 0;
    ox = oy = 0;
    if (sw <= 0 || sh <= 0 || w <= 0 || h <= 0)
        return;
    if (static_cast<long long>(sw) * h >= static_cast<long long>(sh) * w) {
        draw_w = w;
        draw_h = static_cast<int>(static_cast<long long>(sh) * w / sw);
    } else {
        draw_h = h;
        draw_w = static_cast<int>(static_cast<long long>(sw) * h / sh);
    }
    if (draw_w < 1)
        draw_w = 1;
    if (draw_h < 1)
        draw_h = 1;
    ox = (w - draw_w) / 2;
    oy = (h - draw_h) / 2;
}

// Nearest-neighbour blit with alpha-free RGB565. Nearest neighbour is the right
// choice here: at a 4-5x reduction on a 320 mm-wide panel the difference from a
// proper filter is invisible, and it costs one multiply per pixel.
inline void draw_scaled(uint16_t *fb, int fbw, int fbh, const std::vector<uint16_t> &src,
                        int sw, int sh, int x, int y, int w, int h)
{
    if (sw <= 0 || sh <= 0 || w <= 0 || h <= 0)
        return;
    for (int row = 0; row < h; ++row) {
        int dy = y + row;
        if (dy < 0 || dy >= fbh)
            continue;
        int sy = static_cast<int>(static_cast<long long>(row) * sh / h);
        if (sy >= sh)
            sy = sh - 1;
        const uint16_t *srow = src.data() + static_cast<size_t>(sy) * sw;
        uint16_t *drow = fb + static_cast<size_t>(dy) * fbw;
        for (int col = 0; col < w; ++col) {
            int dx = x + col;
            if (dx < 0 || dx >= fbw)
                continue;
            int sx = static_cast<int>(static_cast<long long>(col) * sw / w);
            if (sx >= sw)
                sx = sw - 1;
            drow[dx] = srow[sx];
        }
    }
}

inline std::string human_size(long long bytes)
{
    char buf[32];
    if (bytes < 1024)
        std::snprintf(buf, sizeof(buf), "%lldB", bytes);
    else if (bytes < 1024 * 1024)
        std::snprintf(buf, sizeof(buf), "%lldK", bytes / 1024);
    else
        std::snprintf(buf, sizeof(buf), "%.1fM",
                      static_cast<double>(bytes) / (1024.0 * 1024.0));
    return buf;
}

// "czminicam_20270101_233015.jpg" -> "01 Jan 23:30". Falls back to the mtime
// when the name does not follow rpicam's stamp, so a renamed file still shows a
// time instead of nothing.
inline std::string when_label(const Entry &entry)
{
    struct tm tm {};
    if (entry.name.size() >= 20 && entry.name.compare(0, 10, "czminicam_") == 0) {
        std::string digits = entry.name.substr(10, 15);
        if (digits.size() == 15 && digits[8] == '_') {
            struct tm parsed {};
            parsed.tm_year = std::atoi(digits.substr(0, 4).c_str()) - 1900;
            parsed.tm_mon = std::atoi(digits.substr(4, 2).c_str()) - 1;
            parsed.tm_mday = std::atoi(digits.substr(6, 2).c_str());
            parsed.tm_hour = std::atoi(digits.substr(9, 2).c_str());
            parsed.tm_min = std::atoi(digits.substr(11, 2).c_str());
            if (parsed.tm_mon >= 0 && parsed.tm_mon < 12 && parsed.tm_mday >= 1 &&
                parsed.tm_mday <= 31) {
                tm = parsed;
                char buf[32];
                std::strftime(buf, sizeof(buf), "%d %b %H:%M", &tm);
                return buf;
            }
        }
    }
    time_t t = entry.mtime;
    struct tm *local = std::localtime(&t);
    if (!local)
        return "";
    char buf[32];
    std::strftime(buf, sizeof(buf), "%d %b %H:%M", local);
    return buf;
}

// "czminicam_20270101_233015.jpg" is 28 characters and does not fit 320px at
// the 6px advance of the built-in font, so the chrome shows the stamp only.
inline std::string short_name(const std::string &name)
{
    std::string stem = name;
    size_t dot = stem.find_last_of('.');
    if (dot != std::string::npos)
        stem = stem.substr(0, dot);
    if (stem.size() > 9 && stem.compare(0, 10, "czminicam_") == 0)
        stem = stem.substr(10);
    return stem;
}

inline int clamp_index(int index, int count)
{
    if (count <= 0)
        return 0;
    if (index < 0)
        return 0;
    if (index >= count)
        return count - 1;
    return index;
}

// Delete refuses a directory and reports why; the gallery only ever passes a
// path from its own listing, but a check here keeps that guarantee local.
inline bool delete_photo(const std::string &path, std::string &err)
{
    struct stat st {};
    if (path.empty()) {
        err = "no photo selected";
        return false;
    }
    if (::stat(path.c_str(), &st) != 0) {
        err = "gone: " + std::string(std::strerror(errno));
        return false;
    }
    if (!S_ISREG(st.st_mode)) {
        err = "not a file";
        return false;
    }
    if (::unlink(path.c_str()) != 0) {
        err = "delete: " + std::string(std::strerror(errno));
        return false;
    }
    return true;
}

}  // namespace czphotos

#endif
