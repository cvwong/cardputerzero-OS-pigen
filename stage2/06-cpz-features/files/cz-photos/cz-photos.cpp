#include "cz-photos-core.hpp"
// reuse the panel drawing primitives cz-minicam already ships (font, fill_rect,
// text, framebuffer resolution) rather than keeping a second copy in step
#include "../cz-minicam/cz-minicam-core.hpp"

#include <algorithm>
#include <cerrno>
#include <csignal>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fcntl.h>
#include <linux/fb.h>
#include <linux/input.h>
#include <linux/kd.h>
#include <linux/vt.h>
#include <poll.h>
#include <stdexcept>
#include <string>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <unistd.h>
#include <vector>

using namespace czphotos;
using czminicam::fill_rect;
using czminicam::draw_text;
using czminicam::draw_text_centered;
using czminicam::text_width;
using czminicam::resolve_panel_fb;
using czminicam::PanelW;
using czminicam::PanelH;

namespace {

constexpr size_t PanelPixels = static_cast<size_t>(PanelW) * PanelH;
constexpr uint16_t Black = 0x0000;
constexpr uint16_t White = 0xFFFF;
constexpr uint16_t Cyan = 0x07FF;
constexpr uint16_t Dim = 0x8410;
constexpr uint16_t Red = 0xF800;
constexpr uint16_t Green = 0x07E0;

volatile sig_atomic_t g_stop = 0;

void handle_signal(int)
{
    g_stop = 1;
}

std::string env_string(const char *name)
{
    const char *v = std::getenv(name);
    return v && *v ? std::string(v) : std::string();
}

class Framebuffer {
public:
    explicit Framebuffer(const std::string &path) : path_(path)
    {
        fd_ = open(path.c_str(), O_RDWR | O_CLOEXEC);
        if (fd_ < 0)
            throw std::runtime_error("open " + path + ": " +
                                     std::strerror(errno));
        struct fb_var_screeninfo var {};
        struct fb_fix_screeninfo fix {};
        if (ioctl(fd_, FBIOGET_VSCREENINFO, &var) < 0)
            throw std::runtime_error("FBIOGET_VSCREENINFO " + path + ": " +
                                     std::strerror(errno));
        if (ioctl(fd_, FBIOGET_FSCREENINFO, &fix) < 0)
            throw std::runtime_error("FBIOGET_FSCREENINFO " + path + ": " +
                                     std::strerror(errno));
        if (var.xres != PanelW || var.yres != PanelH)
            throw std::runtime_error(path + " is " + std::to_string(var.xres) +
                                     "x" + std::to_string(var.yres) +
                                     ", expected " + std::to_string(PanelW) +
                                     "x" + std::to_string(PanelH));
        if (var.bits_per_pixel != 16 || var.red.offset != 11 ||
            var.red.length != 5 || var.green.offset != 5 ||
            var.green.length != 6 || var.blue.offset != 0 ||
            var.blue.length != 5)
            throw std::runtime_error(path + " is not 16bpp RGB565");
        if (fix.line_length < static_cast<unsigned>(PanelW * 2))
            throw std::runtime_error(path + " line length too short");
        stride_ = fix.line_length;
        maplen_ = static_cast<size_t>(stride_) * PanelH;
        void *p = mmap(nullptr, maplen_, PROT_READ | PROT_WRITE, MAP_SHARED, fd_, 0);
        if (p == MAP_FAILED)
            throw std::runtime_error("mmap " + path + ": " +
                                     std::strerror(errno));
        mem_ = static_cast<uint8_t *>(p);
    }

    ~Framebuffer()
    {
        if (mem_)
            munmap(mem_, maplen_);
        if (fd_ >= 0)
            close(fd_);
    }

    Framebuffer(const Framebuffer &) = delete;
    Framebuffer &operator=(const Framebuffer &) = delete;

    void unblank()
    {
        if (fd_ >= 0 && ioctl(fd_, FBIOBLANK, VESA_NO_BLANKING) < 0)
            std::fprintf(stderr, "cz-photos: FBIOBLANK: %s\n", std::strerror(errno));
    }

    void blit(const uint16_t *pixels)
    {
        if (stride_ == static_cast<size_t>(PanelW) * 2) {
            std::memcpy(mem_, pixels, PanelPixels * sizeof(uint16_t));
        } else {
            for (int y = 0; y < PanelH; ++y)
                std::memcpy(mem_ + static_cast<size_t>(y) * stride_,
                            pixels + static_cast<size_t>(y) * PanelW,
                            static_cast<size_t>(PanelW) * 2);
        }
    }

    void clear()
    {
        std::vector<uint16_t> blank(PanelPixels, Black);
        blit(blank.data());
    }

private:
    std::string path_;
    int fd_ = -1;
    uint8_t *mem_ = nullptr;
    size_t maplen_ = 0;
    size_t stride_ = 0;
};

int active_vt()
{
    int vt = 1;
    struct vt_stat st {};
    if (ioctl(STDIN_FILENO, VT_GETSTATE, &st) == 0)
        vt = st.v_active;
    else {
        int fd = open("/dev/tty0", O_RDONLY | O_CLOEXEC);
        if (fd >= 0) {
            if (ioctl(fd, VT_GETSTATE, &st) == 0)
                vt = st.v_active;
            close(fd);
        }
    }
    return vt;
}

void set_vt_mode(bool graphics)
{
    char path[32];
    std::snprintf(path, sizeof(path), "/dev/tty%d", active_vt());
    int fd = open(path, O_RDWR | O_CLOEXEC);
    if (fd < 0) {
        std::fprintf(stderr, "cz-photos: open %s: %s\n", path, std::strerror(errno));
        return;
    }
    if (ioctl(fd, KDSETMODE, graphics ? KD_GRAPHICS : KD_TEXT) < 0)
        std::fprintf(stderr, "cz-photos: KDSETMODE %s: %s\n", path,
                     std::strerror(errno));
    close(fd);
}

class Keypad {
public:
    Keypad()
    {
        std::string path = env_string("CZ_PHOTOS_KEYPAD");
        if (path.empty())
            path = "/dev/input/by-path/platform-3f804000.i2c-event";
        fd_ = open(path.c_str(), O_RDONLY | O_NONBLOCK | O_CLOEXEC);
        if (fd_ < 0)
            throw std::runtime_error("open " + path + ": " + std::strerror(errno));
        if (ioctl(fd_, EVIOCGRAB, reinterpret_cast<void *>(1)) == 0)
            grabbed_ = true;
    }
    ~Keypad()
    {
        if (fd_ >= 0) {
            if (grabbed_)
                ioctl(fd_, EVIOCGRAB, reinterpret_cast<void *>(0));
            close(fd_);
        }
    }
    Keypad(const Keypad &) = delete;
    Keypad &operator=(const Keypad &) = delete;
    int fd() const { return fd_; }

private:
    int fd_ = -1;
    bool grabbed_ = false;
};

// Key names are resolved to the actions the gallery needs, so the keypad's
// event codes stay in one place. The TCA8418 on this board reports the number
// row and QWERTY letters as their ASCII codes through evdev KEY_* values.
enum class Key { None, Quit, Next, Prev, Delete, Confirm, Cancel };

Key map_key(int code)
{
    switch (code) {
    case KEY_ESC:
        return Key::Quit;
    case KEY_DOWN:
    case KEY_J:
        return Key::Next;
    case KEY_UP:
    case KEY_K:
        return Key::Prev;
    case KEY_D:
        return Key::Delete;
    case KEY_ENTER:
    case KEY_KPENTER:
    case KEY_Y:
        return Key::Confirm;
    case KEY_LEFT:
    case KEY_N:
        return Key::Cancel;
    case KEY_RIGHT:
        return Key::Next;
    default:
        return Key::None;
    }
}

Key read_key(int fd)
{
    for (;;) {
        struct input_event ev {};
        ssize_t r = read(fd, &ev, sizeof(ev));
        if (r == static_cast<ssize_t>(sizeof(ev))) {
            if (ev.type == EV_KEY && ev.value == 1)
                return map_key(ev.code);
        } else if (r < 0 && errno == EINTR) {
            continue;
        } else if (r < 0) {
            return Key::None;
        }
    }
}

class ConsoleSession {
public:
    explicit ConsoleSession(Framebuffer &fb) : fb_(fb)
    {
        set_vt_mode(true);
        fb_.unblank();
    }
    ~ConsoleSession()
    {
        set_vt_mode(false);
        fb_.unblank();
        std::fputs("\033c", stdout);
        std::fflush(stdout);
    }

private:
    Framebuffer &fb_;
};

// A chrome row is drawn over the photo, so the photo keeps the whole panel
// between them: the title row is 12px and the hint row 14px.
constexpr int HeadH = 13;
constexpr int FootH = 15;
constexpr int PhotoTop = HeadH;
constexpr int PhotoH = PanelH - HeadH - FootH;

void draw_chrome(uint16_t *canvas, const std::vector<Entry> &photos, int index,
                 const std::string &status, uint16_t status_color, bool confirm)
{
    fill_rect(canvas, PanelW, PanelH, 0, 0, PanelW, HeadH, Black);
    draw_text(canvas, PanelW, PanelH, 4, 3, "PHOTOS", Cyan, 1);
    if (!photos.empty()) {
        char counter[32];
        std::snprintf(counter, sizeof(counter), "%d/%d", index + 1,
                      static_cast<int>(photos.size()));
        draw_text(canvas, PanelW, PanelH, PanelW - text_width(counter) - 4, 3,
                  counter, White, 1);
    }
    fill_rect(canvas, PanelW, PanelH, 0, HeadH - 1, PanelW, 1, Dim);
    fill_rect(canvas, PanelW, PanelH, 0, PanelH - FootH, PanelW, FootH, Black);
    fill_rect(canvas, PanelW, PanelH, 0, PanelH - FootH, PanelW, 1, Dim);

    int y = PanelH - FootH + 4;
    if (confirm) {
        const char *msg = "DELETE? ENTER=yes n=no";
        draw_text(canvas, PanelW, PanelH, (PanelW - text_width(msg)) / 2, y,
                  msg, Red, 1);
        return;
    }
    if (!status.empty()) {
        draw_text(canvas, PanelW, PanelH, 4, y, status.c_str(), status_color, 1);
        return;
    }
    if (!photos.empty()) {
        std::string left = when_label(photos[index]) + "  " +
                           human_size(photos[index].size);
        draw_text(canvas, PanelW, PanelH, 4, y, left.c_str(), Dim, 1);
        const char *right = "d=del ESC=quit";
        draw_text(canvas, PanelW, PanelH, PanelW - text_width(right) - 4, y,
                  right, Dim, 1);
    } else {
        const char *msg = "no photos yet - 1 Camera in Photo menu";
        draw_text(canvas, PanelW, PanelH, (PanelW - text_width(msg)) / 2, y,
                  msg, Dim, 1);
    }
}

void draw_preview(uint16_t *canvas, const std::vector<uint16_t> &image, int sw,
                  int sh)
{
    fill_rect(canvas, PanelW, PanelH, 0, PhotoTop, PanelW, PhotoH, Black);
    int dw = 0, dh = 0, ox = 0, oy = 0;
    fit_geometry(sw, sh, PanelW, PhotoH, dw, dh, ox, oy);
    draw_scaled(canvas, PanelW, PanelH, image, sw, sh, ox, PhotoTop + oy, dw, dh);
}

int run_app()
{
    std::string dir = photo_directory();
    std::vector<Entry> photos = list_photos(dir);

    Framebuffer fb(resolve_panel_fb(env_string("CZ_PHOTOS_SYSFS")));
    Keypad keypad;
    ConsoleSession console(fb);
    std::vector<uint16_t> canvas(PanelPixels, Black);
    std::string status = photos.empty() ? "" : "";
    uint16_t status_color = White;
    bool confirm = false;
    int index = 0;

    // Only one photo is decoded at a time: decoded 384x288 RGB565 is ~200 KB,
    // and the next frame is not needed until a key arrives.
    std::vector<uint16_t> image;
    int iw = 0, ih = 0;
    std::string loaded_path;
    std::string decode_error;

    auto load = [&](int at) {
        if (photos.empty())
            return;
        if (photos[at].path == loaded_path && !image.empty())
            return;
        image.clear();
        iw = ih = 0;
        decode_error.clear();
        std::string err;
        if (!decode_jpeg(photos[at].path, PanelW, PhotoH, image, iw, ih, err))
            decode_error = err;
        loaded_path = image.empty() ? std::string() : photos[at].path;
    };

    auto repaint = [&]() {
        std::fill(canvas.begin(), canvas.end(), Black);
        if (photos.empty()) {
            draw_chrome(canvas.data(), photos, 0, status, status_color, false);
            fb.blit(canvas.data());
            return;
        }
        index = clamp_index(index, static_cast<int>(photos.size()));
        load(index);
        if (!image.empty())
            draw_preview(canvas.data(), image, iw, ih);
        else {
            fill_rect(canvas.data(), PanelW, PanelH, 0, PhotoTop, PanelW, PhotoH, Black);
            std::string msg = decode_error.empty() ? "loading" : decode_error;
            draw_text_centered(canvas.data(), PanelW, PanelH,
                               PhotoTop + PhotoH / 2, msg.c_str(),
                               decode_error.empty() ? Dim : Red, 1);
        }
        draw_chrome(canvas.data(), photos, index, status, status_color, confirm);
        fb.blit(canvas.data());
    };

    repaint();
    while (!g_stop) {
        struct pollfd fds[1] {};
        fds[0].fd = keypad.fd();
        fds[0].events = POLLIN;
        int pr = poll(fds, 1, 250);
        if (pr < 0) {
            if (errno == EINTR)
                continue;
            throw std::runtime_error(std::string("poll: ") + std::strerror(errno));
        }
        if (pr == 0)
            continue;
        if (!(fds[0].revents & POLLIN))
            continue;
        Key key = read_key(keypad.fd());
        if (key == Key::None)
            continue;

        if (confirm) {
            // Destructive action needs a second, explicit keypress: the keypad
            // is a 56-key matrix and 'd' sits next to the arrow the user is
            // already resting a finger on.
            if (key == Key::Confirm) {
                std::string err;
                if (delete_photo(photos[index].path, err)) {
                    status = "deleted " + short_name(photos[index].name);
                    status_color = Green;
                    photos = list_photos(dir);
                    index = clamp_index(index, static_cast<int>(photos.size()));
                    loaded_path.clear();
                } else {
                    status = err;
                    status_color = Red;
                }
            } else if (key == Key::Cancel || key == Key::Delete) {
                status = "kept";
                status_color = Dim;
            }
            confirm = false;
            repaint();
            continue;
        }

        switch (key) {
        case Key::Quit:
            g_stop = 1;
            break;
        case Key::Next:
            if (!photos.empty()) {
                index = (index + 1) % static_cast<int>(photos.size());
                status.clear();
                repaint();
            }
            break;
        case Key::Prev:
            if (!photos.empty()) {
                index = (index - 1 + static_cast<int>(photos.size())) %
                        static_cast<int>(photos.size());
                status.clear();
                repaint();
            }
            break;
        case Key::Delete:
            if (!photos.empty()) {
                confirm = true;
                status.clear();
                repaint();
            }
            break;
        default:
            break;
        }
    }
    return 0;
}

}  // namespace

#ifndef CZ_PHOTOS_NO_MAIN
int main()
{
    std::signal(SIGINT, handle_signal);
    std::signal(SIGTERM, handle_signal);
    try {
        return run_app();
    } catch (const std::exception &e) {
        std::fprintf(stderr, "cz-photos: %s\n", e.what());
        return 1;
    }
}
#endif
