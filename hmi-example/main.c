/* Minimal MACHMI example HMI — proves the framebuffer + resistive touch work.
 *
 * LVGL v9 on /dev/fb0 (800x480), touch on /dev/input/event1. Draws a title and a
 * button with a tap counter. This is a starting point: replace it with your own
 * application (Modbus client, dashboard, whatever). Build with build.sh, then bake
 * it into the image with image/bake-image.sh so it auto-starts at boot.
 *
 * No GPU on the i.MX6ULL — LVGL (software-rendered) is the right toolkit, not a
 * browser/Qt-WebEngine stack.
 */
#include "lvgl/lvgl.h"
#include <unistd.h>
#include <stdio.h>

static int taps;
static lv_obj_t *count_lbl;

static void btn_cb(lv_event_t *e)
{
    (void)e;
    lv_label_set_text_fmt(count_lbl, "taps: %d", ++taps);
}

int main(void)
{
    lv_init();

    lv_display_t *disp = lv_linux_fbdev_create();
    lv_linux_fbdev_set_file(disp, "/dev/fb0");
    lv_evdev_create(LV_INDEV_TYPE_POINTER, "/dev/input/event1");

    lv_obj_t *scr = lv_screen_active();
    lv_obj_set_style_bg_color(scr, lv_color_hex(0x0f172a), 0);

    lv_obj_t *title = lv_label_create(scr);
    lv_label_set_text(title, "MACHMI — it's alive");
    lv_obj_set_style_text_color(title, lv_color_hex(0xe2e8f0), 0);
    lv_obj_set_style_text_font(title, &lv_font_montserrat_28, 0);
    lv_obj_align(title, LV_ALIGN_TOP_MID, 0, 40);

    lv_obj_t *btn = lv_button_create(scr);
    lv_obj_set_size(btn, 240, 90);
    lv_obj_center(btn);
    lv_obj_add_event_cb(btn, btn_cb, LV_EVENT_CLICKED, NULL);
    lv_obj_t *bl = lv_label_create(btn);
    lv_label_set_text(bl, "Tap me");
    lv_obj_center(bl);

    count_lbl = lv_label_create(scr);
    lv_label_set_text(count_lbl, "taps: 0");
    lv_obj_set_style_text_color(count_lbl, lv_color_hex(0x38bdf8), 0);
    lv_obj_set_style_text_font(count_lbl, &lv_font_montserrat_20, 0);
    lv_obj_align(count_lbl, LV_ALIGN_BOTTOM_MID, 0, -40);

    printf("MACHMI example HMI up (fb0 800x480, touch event1)\n");
    while (1) {
        lv_timer_handler();
        usleep(5000);
    }
    return 0;
}
