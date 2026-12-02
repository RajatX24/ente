/**
 * Return true if a gallery-wide keyboard shortcut should ignore {@link event}
 * because something more specific owns the keypress: another handler already
 * consumed it, the user is typing in a text field, or a dialog or menu is
 * showing on top of the gallery (those handle their own Escape).
 */
export const isGalleryShortcutBlocked = (event: KeyboardEvent) => {
    if (event.defaultPrevented) return true;
    // The target is not always an element (e.g. the event may be dispatched
    // on the document itself), so check before calling element methods.
    const target = event.target;
    if (
        target &&
        "closest" in target &&
        (target as Element).closest(
            'input:not([type="checkbox"]), textarea, [contenteditable="true"]',
        )
    )
        return true;
    return Array.from(
        document.querySelectorAll<HTMLElement>(
            '[role="dialog"], [role="alertdialog"], [role="menu"]',
        ),
    ).some(
        (element) =>
            element.getClientRects().length > 0 &&
            !element.closest('[aria-hidden="true"]') &&
            getComputedStyle(element).visibility !== "hidden",
    );
};
