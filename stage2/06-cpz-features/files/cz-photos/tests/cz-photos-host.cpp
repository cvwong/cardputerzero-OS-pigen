// Host tests for cz-photos' core: no framebuffer, no keypad, no root.
//
// The JPEG decode is driven against a file this test writes itself, so it fails
// if libjpeg's error path ever starts calling exit() again instead of returning
// an error.
#include "../cz-photos-core.hpp"

#include <cstdio>
#include <cstring>
#include <fstream>
#include <iostream>
#include <jpeglib.h>
#include <string>
#include <sys/stat.h>
#include <unistd.h>
#include <vector>

namespace {

int failures = 0;

void check(bool ok, const std::string &what, const std::string &detail = "")
{
    if (ok) {
        std::cout << "PASS: " << what << "\n";
    } else {
        std::cout << "FAIL: " << what;
        if (!detail.empty())
            std::cout << "  (" << detail << ")";
        std::cout << "\n";
        ++failures;
    }
}

// Write a small solid-colour baseline JPEG so the decoder has real input:
// libjpeg refuses a hand-built header, and a synthetic file also proves the
// RGB565 conversion on a known colour.
bool write_jpeg(const std::string &path, int w, int h, int r, int g, int b)
{
    FILE *f = std::fopen(path.c_str(), "wb");
    if (!f)
        return false;
    struct jpeg_compress_struct c {};
    struct jpeg_error_mgr err {};
    c.err = jpeg_std_error(&err);
    jpeg_create_compress(&c);
    jpeg_stdio_dest(&c, f);
    c.image_width = w;
    c.image_height = h;
    c.input_components = 3;
    c.in_color_space = JCS_RGB;
    jpeg_set_defaults(&c);
    jpeg_set_quality(&c, 92, TRUE);
    jpeg_start_compress(&c, TRUE);
    std::vector<unsigned char> row(static_cast<size_t>(w) * 3);
    for (int x = 0; x < w; ++x) {
        row[x * 3] = static_cast<unsigned char>(r);
        row[x * 3 + 1] = static_cast<unsigned char>(g);
        row[x * 3 + 2] = static_cast<unsigned char>(b);
    }
    unsigned char *rows[1] = {row.data()};
    while (c.next_scanline < c.image_height)
        jpeg_write_scanlines(&c, rows, 1);
    jpeg_finish_compress(&c);
    jpeg_destroy_compress(&c);
    std::fclose(f);
    return true;
}

long long file_size(const std::string &path)
{
    struct stat st {};
    if (::stat(path.c_str(), &st) != 0)
        return -1;
    return static_cast<long long>(st.st_size);
}

}  // namespace

int main(int argc, char **argv)
{
    // argv[1]: a directory to write into. Defaults to a temp dir so `make test`
    // works bare.
    std::string dir = argc > 1 ? argv[1] : "/tmp/cz-photos-test";
    std::system(("mkdir -p " + dir).c_str());
    std::system(("rm -f " + dir + "/*").c_str());

    using namespace czphotos;

    // ---- photo selection -------------------------------------------------
    check(is_photo_name("czminicam_20270101_120000.jpg"), "a .jpg is a photo");
    check(is_photo_name("PHOTO.JPG"), "uppercase .JPG is still a photo");
    check(is_photo_name("a.jpeg"), "a .jpeg is a photo");
    check(is_photo_name("x.png"), "a .png is listed");
    check(!is_photo_name("notes.txt"), "a .txt is not a photo");
    check(!is_photo_name("jpg"), "a bare 'jpg' is not a photo");
    check(!is_photo_name("archive.jpg.txt"), "a .jpg inside a longer suffix is not a photo");

    // ---- listing ---------------------------------------------------------
    const std::string a = dir + "/czminicam_20270101_120000.jpg";
    const std::string b = dir + "/czminicam_20270101_130000.jpg";
    const std::string c = dir + "/old.JPG";
    write_jpeg(a, 64, 48, 255, 0, 0);
    write_jpeg(b, 64, 48, 0, 255, 0);
    write_jpeg(c, 64, 48, 0, 0, 255);
    std::ofstream(dir + "/notes.txt") << "not a photo\n";

    auto photos = list_photos(dir);
    check(photos.size() == 3, "the listing holds the three photo files",
          "got " + std::to_string(photos.size()));
    check(photos[0].name == "old.JPG", "newest is first, whatever the extension case",
          photos.empty() ? "empty" : photos[0].name);
    check(photos.back().name == "czminicam_20270101_120000.jpg",
          "the oldest is last", photos.empty() ? "empty" : photos.back().name);
    check(photos[0].size > 0, "each entry carries its size",
          std::to_string(photos[0].size));

    // A missing directory must yield an empty list, not a crash: a fresh
    // device has never had a photo taken.
    auto none = list_photos(dir + "/does-not-exist");
    check(none.empty(), "a missing photo directory lists as empty");

    // ---- decode ----------------------------------------------------------
    std::vector<uint16_t> image;
    int iw = 0, ih = 0;
    std::string err;
    check(decode_jpeg(a, 160, 85, image, iw, ih, err), "a real JPEG decodes",
          err);
    check(iw > 0 && ih > 0, "the decoded image reports its size",
          std::to_string(iw) + "x" + std::to_string(ih));
    check(static_cast<size_t>(iw) * ih == image.size(),
          "the pixel buffer matches the reported size");
    // Pure red must come out as saturated red in RGB565 (0xF800).
    bool any_red = false;
    for (uint16_t p : image)
        if (p == 0xF800) {
            any_red = true;
            break;
        }
    check(any_red, "red decodes to RGB565 red");

    // DCT scaling: a 1640x1232 photo (cz-minicam's still size) must decode to
    // something near the panel, not the full 1.6 MP, or the board runs out of
    // memory on a 512 MB device.
    const std::string big = dir + "/czminicam_20270101_140000.jpg";
    write_jpeg(big, 1640, 1232, 40, 40, 40);
    std::vector<uint16_t> scaled;
    int sw = 0, sh = 0;
    std::string serr;
    check(decode_jpeg(big, 320, 155, scaled, sw, sh, serr),
          "a 1640x1232 still decodes", serr);
    check(sw <= 320 * 2 && sh <= 155 * 2,
          "a full-size still decodes near the panel, not at 1.6MP",
          std::to_string(sw) + "x" + std::to_string(sh));
    check(static_cast<size_t>(sw) * sh < 320 * 155 * 4,
          "the decoded buffer stays small enough for this board",
          std::to_string(static_cast<size_t>(sw) * sh) + " px");

    // ---- decode errors ---------------------------------------------------
    const std::string junk = dir + "/broken.jpg";
    std::ofstream(junk, std::ios::binary) << "this is not a JPEG at all\n";
    std::vector<uint16_t> bad;
    int bw = 0, bh = 0;
    std::string berr;
    check(!decode_jpeg(junk, 320, 155, bad, bw, bh, berr),
          "a non-JPEG reports an error instead of exiting", berr);
    check(!berr.empty(), "and the error says something");

    check(!decode_jpeg(dir + "/missing.jpg", 320, 155, bad, bw, bh, berr),
          "a missing file reports an error", berr);

    // ---- geometry --------------------------------------------------------
    int dw = 0, dh = 0, ox = 0, oy = 0;
    fit_geometry(320, 200, 320, 155, dw, dh, ox, oy);
    check(dh == 155 && dw == 248 && oy == 0 && ox == (320 - 248) / 2,
          "a 3:2 photo is limited by the box height, not stretched",
          std::to_string(dw) + "x" + std::to_string(dh) + " at " +
          std::to_string(ox));
    fit_geometry(1640, 1232, 320, 155, dw, dh, ox, oy);
    check(dh == 155 && dw == 206, "a cz-minicam still keeps its 4:3 aspect",
          std::to_string(dw) + "x" + std::to_string(dh));
    fit_geometry(200, 200, 320, 155, dw, dh, ox, oy);
    check(dh == 155 && dw == 155 && ox == (320 - 155) / 2 && oy == 0,
          "a square image letterboxes with equal side bars",
          std::to_string(dw) + "x" + std::to_string(dh) + " at " +
          std::to_string(ox));
    fit_geometry(0, 0, 320, 155, dw, dh, ox, oy);
    check(dw == 0 && dh == 0, "a zero-size image yields no geometry");

    // ---- scaling ---------------------------------------------------------
    std::vector<uint16_t> fb(320 * 170, 0);
    std::vector<uint16_t> src(4 * 2, 0x1234);
    draw_scaled(fb.data(), 320, 170, src, 4, 2, 10, 10, 8, 4);
    bool painted = false;
    for (int y = 10; y < 14; ++y)
        for (int x = 10; x < 18; ++x)
            if (fb[static_cast<size_t>(y) * 320 + x] == 0x1234)
                painted = true;
    check(painted, "draw_scaled paints the requested box");

    // A box that runs off the panel must clip, not write out of bounds. The
    // check is that the buffer stays untouched outside the panel.
    std::vector<uint16_t> guard(320 * 170, 0);
    std::vector<uint16_t> big_src(8 * 8, 0x7E0);
    draw_scaled(guard.data(), 320, 170, big_src, 8, 8, 316, 166, 40, 40);
    bool clipped = true;
    for (size_t i = 0; i < guard.size(); ++i) {
        int x = static_cast<int>(i % 320), y = static_cast<int>(i / 320);
        bool inside = x >= 316 && y >= 166;
        if (!inside && guard[i] != 0)
            clipped = false;
    }
    check(clipped, "draw_scaled clips at the panel edge");

    // ---- labels ----------------------------------------------------------
    Entry stamped;
    stamped.name = "czminicam_20270101_233015.jpg";
    check(when_label(stamped) == "01 Jan 23:30",
          "a rpicam stamp becomes a readable time", when_label(stamped));
    Entry renamed;
    renamed.name = "holiday.jpg";
    renamed.mtime = 1767218400;  // any fixed instant
    check(!when_label(renamed).empty(),
          "a renamed photo falls back to its mtime", when_label(renamed));
    Entry plain;
    plain.name = "abc.jpg";
    check(short_name(plain.name) == "abc", "short_name strips the extension",
          short_name(plain.name));
    check(short_name(stamped.name) == "20270101_233015",
          "short_name drops the czminicam_ prefix", short_name(stamped.name));

    check(human_size(512) == "512B", "512 bytes reads as 512B", human_size(512));
    check(human_size(2048) == "2K", "2 KB reads as 2K", human_size(2048));
    check(human_size(5 * 1024 * 1024) == "5.0M", "5 MB reads as 5.0M",
          human_size(5 * 1024 * 1024));

    // ---- index clamping --------------------------------------------------
    check(clamp_index(-5, 3) == 0, "a negative index clamps to the first photo");
    check(clamp_index(9, 3) == 2, "an over-large index clamps to the last");
    check(clamp_index(0, 0) == 0, "an empty list clamps to 0 without crashing");

    // ---- delete ----------------------------------------------------------
    const std::string doomed = dir + "/czminicam_20270101_150000.jpg";
    write_jpeg(doomed, 32, 32, 10, 20, 30);
    std::string derr;
    check(file_size(doomed) > 0, "the photo to delete exists");
    check(delete_photo(doomed, derr), "delete removes a photo file", derr);
    check(file_size(doomed) == -1, "and it is gone from the directory");
    check(!delete_photo(dir, derr), "delete refuses a directory", derr);
    check(!delete_photo(dir + "/missing.jpg", derr),
          "delete reports a file that is already gone", derr);
    check(!derr.empty(), "and says why");

    // Deleting every photo must leave the folder, not remove it: the camera
    // writes into it on the next shot.
    for (const auto &e : list_photos(dir))
        delete_photo(e.path, derr);
    check(list_photos(dir).empty(), "deleting all leaves an empty folder");
    check(file_size(dir) >= 0, "and the folder itself still exists");

    std::system(("rm -rf " + dir).c_str());
    if (failures == 0) {
        std::cout << "\nCZ-PHOTOS-HOST OK\n";
        return 0;
    }
    std::cout << "\n" << failures << " CHECK(S) FAILED\n";
    return 1;
}
