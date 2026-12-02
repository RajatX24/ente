import { useEffect } from "react";
import { isGalleryShortcutBlocked } from "../keyboard-shortcuts";
import { usePhotosNavigation } from "./PhotosNavigationContext";

/**
 * DOM id of the Settings button in the navigation rail. The cleanup screens are
 * opened from Settings, so that is where keyboard focus goes back to when one
 * is dismissed with Escape.
 */
export const gallerySettingsButtonID = "gallery-settings-button";

/**
 * Handle a keydown while a cleanup screen (Duplicates or Large files) is open:
 * Escape dismisses it, unless a dialog, menu, file viewer or text field owns
 * the keypress. Returns true if the screen was dismissed.
 */
export const handleCleanupKeyDown = (
    event: KeyboardEvent,
    dismiss: () => void,
) => {
    if (event.key !== "Escape" || isGalleryShortcutBlocked(event)) return false;
    event.preventDefault();
    const focused = document.activeElement;
    dismiss();
    // If focus was inside the screen it disappears with it, leaving keyboard
    // users at the top of the page. Wait for React to remove the screen, then
    // move focus back to where the screen was opened from.
    requestAnimationFrame(() => {
        if (focused && focused !== document.body && focused.isConnected) return;
        document.getElementById(gallerySettingsButtonID)?.focus();
    });
    return true;
};

/**
 * Listen for Escape on {@link target} and dismiss the cleanup screen. Returns a
 * function that stops listening.
 */
export const listenForCleanupEscape = (
    target: EventTarget,
    dismiss: () => void,
) => {
    const handler = (event: Event) =>
        handleCleanupKeyDown(event as KeyboardEvent, dismiss);
    target.addEventListener("keydown", handler);
    return () => target.removeEventListener("keydown", handler);
};

/**
 * Close the cleanup screen when the user presses Escape, the same way the
 * settings drawers and dialogs it is opened from can be closed.
 *
 * Pass `enabled = false` while the screen is busy (for example, removing
 * files) so that a stray Escape does not hide its progress and result.
 */
export const useCleanupEscape = (enabled: boolean) => {
    const { dismissCleanupView } = usePhotosNavigation();
    useEffect(
        () =>
            enabled
                ? listenForCleanupEscape(document, dismissCleanupView)
                : undefined,
        [enabled, dismissCleanupView],
    );
};
