import type { Collection } from "ente-media/collection";
import type { EnteFile } from "ente-media/file";
import { PseudoCollectionID } from "ente-new/photos/services/collection-summary";
import { expect, test } from "vitest";
import { homeDestination } from "../src/components/gallery/navigation/navigation-state";
import {
    galleryReducer,
    initialGalleryState,
} from "../src/components/gallery/reducer";
import {
    albumFiles,
    albumView,
} from "../src/components/gallery/sections/albums/album-files";

// Me (1) and my partner (2). I own "Camera" (10) and share it with my partner.
// My partner owns "Trip" (20) and shares it back with me. When my partner put
// my photo into "Trip", the client created a copy owned by them, so the same
// picture now reaches me twice under two different file IDs.
const me = 1;
const partner = 2;

const collection = (id: number, ownerID: number): Collection => ({
    id,
    name: `Album ${id}`,
    type: "album",
    owner: { id: ownerID },
    key: "collection-key",
    sharees: [],
    publicURLs: [],
    updationTime: 1,
});

const file = (
    id: number,
    collectionID: number,
    ownerID: number,
    hash: string,
): EnteFile => ({
    id,
    collectionID,
    ownerID,
    key: "file-key",
    file: { decryptionHeader: "" },
    thumbnail: { decryptionHeader: "" },
    updationTime: id,
    metadata: {
        fileType: 0,
        title: `${id}.jpg`,
        creationTime: id,
        modificationTime: id,
        hash,
    },
});

const mount = (collectionFiles: EnteFile[]) =>
    galleryReducer(initialGalleryState, {
        type: "mount",
        user: { id: me, email: "me@example.test", token: "test-token" },
        familyData: undefined,
        collections: [collection(10, me), collection(20, partner)],
        collectionFiles,
        trashItems: [],
    });

const original = file(1, 10, me, "h1");
const partnersCopy = file(2, 20, partner, "h1");
const partnersOwnPhoto = file(3, 20, partner, "h3");

test("the All timeline shows my original, not my partner's copy of it", () => {
    const state = mount([original, partnersCopy, partnersOwnPhoto]);
    const files = albumFiles(state, albumView(state, homeDestination));
    expect(files.map((f) => f.id).sort()).toEqual([1, 3]);
});

test("the All summary count and cover match what the timeline shows", () => {
    // Newest first, as synced; the partner's copy is the newest entry.
    const state = mount([partnersCopy, original]);
    const all = state.normalCollectionSummaries.get(PseudoCollectionID.all);
    expect(all?.fileCount).toBe(1);
    expect(all?.coverFile?.id).toBe(original.id);
    expect(all?.latestFile?.id).toBe(original.id);
});

test("a partner's copy still shows when I do not own the photo", () => {
    const state = mount([partnersCopy, partnersOwnPhoto]);
    const all = state.normalCollectionSummaries.get(PseudoCollectionID.all);
    expect(all?.fileCount).toBe(2);
});

test("the partner's album still shows their copy", () => {
    const state = mount([original, partnersCopy, partnersOwnPhoto]);
    const view = albumView(state, { ...homeDestination, collectionID: 20 });
    expect(
        albumFiles(state, view)
            .map((f) => f.id)
            .sort(),
    ).toEqual([2, 3]);
    expect(state.normalCollectionSummaries.get(20)?.fileCount).toBe(2);
});
