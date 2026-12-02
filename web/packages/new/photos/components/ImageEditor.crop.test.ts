import { describe, expect, test } from "vitest";
import {
    cropBoxToFractions,
    minCropSize,
    moveCropBox,
    resizeCropBox,
    type CropRect,
} from "./ImageEditor.crop";

// An image displayed at (100, 50) with a size of 400 x 300.
const image: CropRect = { x: 100, y: 50, width: 400, height: 300 };

describe("moveCropBox", () => {
    const start: CropRect = { x: 150, y: 100, width: 100, height: 100 };

    test("moves by exactly the pointer delta", () => {
        expect(moveCropBox(start, 30, -20, image)).toEqual({
            ...start,
            x: 180,
            y: 80,
        });
    });

    test("does not move when the pointer has not moved", () => {
        // Regression: the drag used to be anchored at the centre of the box
        // instead of the pointer, so the box jumped as soon as a drag began.
        expect(moveCropBox(start, 0, 0, image)).toEqual(start);
    });

    test("keeps the box inside the image", () => {
        expect(moveCropBox(start, 10_000, 10_000, image)).toEqual({
            ...start,
            x: 400,
            y: 250,
        });
        expect(moveCropBox(start, -10_000, -10_000, image)).toEqual({
            ...start,
            x: 100,
            y: 50,
        });
    });
});

describe("resizeCropBox", () => {
    const start: CropRect = { x: 150, y: 100, width: 100, height: 100 };

    test("grows the bottom right corner by the pointer delta", () => {
        expect(resizeCropBox(start, 50, 25, image)).toEqual({
            ...start,
            width: 150,
            height: 125,
        });
    });

    test("does not grow past the image", () => {
        expect(resizeCropBox(start, 10_000, 10_000, image)).toEqual({
            ...start,
            width: 350,
            height: 250,
        });
    });

    test("does not shrink to a zero or negative size", () => {
        expect(resizeCropBox(start, -10_000, -10_000, image)).toEqual({
            ...start,
            width: minCropSize,
            height: minCropSize,
        });
    });
});

describe("cropBoxToFractions", () => {
    test("maps the box onto image fractions", () => {
        expect(
            cropBoxToFractions(
                { x: 200, y: 125, width: 200, height: 150 },
                image,
            ),
        ).toEqual({ left: 0.25, top: 0.25, right: 0.75, bottom: 0.75 });
    });

    test("covering the whole image yields the full range", () => {
        expect(cropBoxToFractions(image, image)).toEqual({
            left: 0,
            top: 0,
            right: 1,
            bottom: 1,
        });
    });
});
