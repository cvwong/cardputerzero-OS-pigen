// Render cz-photos' screens to PPM at 320x170 so the layout can be inspected.
//
// The main binary needs an fb and a keypad; this harness drives the same
// drawing functions against an in-memory canvas and writes images instead.
#define CZ_PHOTOS_NO_MAIN
#include "../cz-photos.cpp"

#include <cstdio>

namespace {

void write_ppm(const std::string &path, const std::vector<uint16_t> &px,
               int w, int h)
{
    FILE *f = std::fopen(path.c_str(), "wb");
    if (!f)
        return;
    std::fprintf(f, "P6\n%d %d\n255\n", w, h);
    for (int i = 0; i < w * h; ++i) {
        uint16_t v = px[i];
        unsigned char rgb[3] = {
            static_cast<unsigned char>(((v >> 11) & 0x1F) * 255 / 31),
            static_cast<unsigned char>(((v >> 5) & 0x3F) * 255 / 63),
            static_cast<unsigned char>((v & 0x1F) * 255 / 31)};
        std::fwrite(rgb, 1, 3, f);
    }
    std::fclose(f);
}

}  // namespace

int main(int argc, char **argv)
{
    std::string dir = argc > 1 ? argv[1] : "/tmp/cz-photos-shots";
    std::system(("mkdir -p " + dir).c_str());

    std::vector<Entry> photos;
    for (const char *name : {"czminicam_20270102_101500.jpg", "czminicam_20270101_233015.jpg",
                             "czminicam_20261231_180000.jpg"}) {
        Entry e;
        e.name = name;
        e.path = dir + "/" + name;
        e.size = 214589;
        e.mtime = 1767000000;
        photos.push_back(e);
    }

    // Photo 1: red, 4:3, like a cz-minicam still.
    std::vector<uint16_t> red(64 * 48, 0xF800);
    std::vector<uint16_t> canvas(PanelPixels, 0);
    draw_preview(canvas.data(), red, 64, 48);
    // A bright band so the letterbox bars are obvious.
    for (int y = PhotoTop; y < PhotoTop + PhotoH; y += 10)
        for (int x = 0; x < PanelW; ++x)
            canvas[static_cast<size_t>(y) * PanelW + x] ^= 0x0841;
    draw_chrome(canvas.data(), photos, 0, "", White, false);
    write_ppm(dir + "/photo.ppm", canvas, PanelW, PanelH);

    // Confirm row.
    std::fill(canvas.begin(), canvas.end(), 0);
    draw_preview(canvas.data(), red, 64, 48);
    draw_chrome(canvas.data(), photos, 0, "", White, true);
    write_ppm(dir + "/confirm.ppm", canvas, PanelW, PanelH);

    // Status row (after deleting).
    std::fill(canvas.begin(), canvas.end(), 0);
    draw_preview(canvas.data(), red, 64, 48);
    draw_chrome(canvas.data(), photos, 1, "deleted 20270102_101500", Green, false);
    write_ppm(dir + "/deleted.ppm", canvas, PanelW, PanelH);

    // Empty state.
    std::fill(canvas.begin(), canvas.end(), 0);
    std::vector<Entry> none;
    draw_chrome(canvas.data(), none, 0, "", White, false);
    write_ppm(dir + "/empty.ppm", canvas, PanelW, PanelH);

    // Decode error state.
    std::fill(canvas.begin(), canvas.end(), 0);
    draw_preview(canvas.data(), red, 64, 48);
    draw_chrome(canvas.data(), photos, 2, "not a readable JPEG", Red, false);
    write_ppm(dir + "/error.ppm", canvas, PanelW, PanelH);
    std::printf("wrote %s\n", dir.c_str());
    return 0;
}
