import { describe, expect, test, vi } from "vitest";

vi.mock("hls-video-element", () => ({}));
vi.mock("media-chrome", () => ({ MediaMuteButton: Object }));
vi.mock("media-chrome/menu", () => ({
    MediaChromeMenu: Object,
    MediaChromeMenuButton: Object,
}));
vi.mock("i18next", () => ({ t: (key: string) => key }));

const { FileViewerPhotoSwipe } =
    await import("ente-gallery/components/viewer/photoswipe");

// Call the real closeIfNeeded against a stand-in PhotoSwipe instance, and
// record the hide animation duration PhotoSwipe would read when closing.
const closeAndCaptureDuration = (
    ...args: Parameters<
        InstanceType<typeof FileViewerPhotoSwipe>["closeIfNeeded"]
    >
) => {
    const durations: unknown[] = [];
    const pswp = {
        options: { hideAnimationDuration: 333 },
        close() {
            durations.push(this.options.hideAnimationDuration);
        },
    };
    FileViewerPhotoSwipe.prototype.closeIfNeeded.call(
        { pswp } as never,
        ...args,
    );
    return durations;
};

describe("FileViewerPhotoSwipe.closeIfNeeded", () => {
    test("keeps the fade-out animation for a normal close", () => {
        expect(closeAndCaptureDuration()).toEqual([333]);
    });

    test("keeps the fade-out animation when asked to animate", () => {
        expect(closeAndCaptureDuration({ animate: true })).toEqual([333]);
    });

    test("closes instantly after a browser swipe-back", () => {
        expect(closeAndCaptureDuration({ animate: false })).toEqual([0]);
    });
});
