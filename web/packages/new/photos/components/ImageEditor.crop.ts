/**
 * A rectangle in CSS pixels, relative to the editor's preview container.
 *
 * Used both for the crop box and for the bounds of the displayed image.
 */
export interface CropRect {
    x: number;
    y: number;
    width: number;
    height: number;
}

/** The smallest the crop box can be resized to, in CSS pixels. */
export const minCropSize = 20;

const clamp = (value: number, min: number, max: number) =>
    Math.max(min, Math.min(max, value));

/**
 * Return the crop box obtained by moving {@link start} by ({@link dx},
 * {@link dy}), keeping it fully inside {@link bounds}.
 *
 * The delta is measured from where the gesture started (not from the previous
 * pointer event), so repeated calls during a drag do not accumulate error.
 */
export const moveCropBox = (
    start: CropRect,
    dx: number,
    dy: number,
    bounds: CropRect,
): CropRect => ({
    ...start,
    x: clamp(start.x + dx, bounds.x, bounds.x + bounds.width - start.width),
    y: clamp(start.y + dy, bounds.y, bounds.y + bounds.height - start.height),
});

/**
 * Return the crop box obtained by dragging the bottom-right corner of
 * {@link start} by ({@link dx}, {@link dy}), keeping the box inside
 * {@link bounds} and no smaller than {@link minCropSize}.
 */
export const resizeCropBox = (
    start: CropRect,
    dx: number,
    dy: number,
    bounds: CropRect,
): CropRect => {
    const maxWidth = bounds.x + bounds.width - start.x;
    const maxHeight = bounds.y + bounds.height - start.y;
    return {
        ...start,
        width: clamp(
            start.width + dx,
            Math.min(minCropSize, maxWidth),
            maxWidth,
        ),
        height: clamp(
            start.height + dy,
            Math.min(minCropSize, maxHeight),
            maxHeight,
        ),
    };
};

/**
 * Convert a crop box (in CSS pixels, relative to the preview container) into
 * the normalized [0, 1] crop fractions of the displayed image.
 */
export const cropBoxToFractions = (crop: CropRect, image: CropRect) => {
    const fraction = (value: number) => clamp(value, 0, 1);
    return {
        left: fraction((crop.x - image.x) / image.width),
        top: fraction((crop.y - image.y) / image.height),
        right: fraction((crop.x + crop.width - image.x) / image.width),
        bottom: fraction((crop.y + crop.height - image.y) / image.height),
    };
};
