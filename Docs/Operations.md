# Windlass operations and how each is tested

Every user-facing operation, with where it's tested. **Auto** rows run in the unit-test target;
those marked *(S3)* run against a local S3 server and are skipped without one. **Manual** rows
cover the parts that need a real mouse, a real Finder, or another app; they have a short checklist
at the end.

## Running the server-backed tests

```sh
Scripts/local-s3.sh start   # rclone serve s3 on 127.0.0.1:47821, fresh fixture buckets
# run the Windlass scheme's tests as usual (Xcode ⌘U, or the test action)
Scripts/local-s3.sh stop
```

Each test works under its own `run-…/` prefix in the `it-alpha`/`it-beta` buckets and removes it
afterwards. `it-fixed` holds fixed contents that tests only read. Connections and secrets are
in memory, so the tests never touch your saved connections or Keychain. The one exception to
staying inside the server: the Downloads test writes one uniquely named file and one folder
to `~/Downloads`, and deletes both.

## Drag and drop

There's one drag source: rows of the object table (objects, folders, and buckets; one row or a
multi-selection). It carries a file promise for Finder and the app's own payload for drops
inside the app.

| Drag | Onto | Expected | Test |
|---|---|---|---|
| Object (any extension) | Finder | File with the object's own name and bytes | Auto (S3): `DragAndDropTests.anObjectDraggedToFinderArrivesWithItsNameAndContents` |
| Folder | Finder | Folder holding its whole subtree | Auto (S3): `…aFolderDraggedToFinderArrivesAsAFolderOfEverythingInIt` |
| Bucket | Finder | Folder holding the bucket's contents | Auto (S3): `…aBucketDraggedToFinderArrivesAsAFolderOfItsContents` |
| Several rows | Finder | Each arrives | Auto (S3): `…severalRowsDraggedToFinderEachArrive` |
| Finder files | Table (empty space) | Upload into the folder shown; it refreshes | Auto (S3): `…finderFilesDroppedOnTheTableUploadIntoTheFolderShown` |
| Finder files | Folder row | Upload into that folder | Auto (S3): `…finderFilesDroppedOnAFolderRowUploadIntoThatFolder` |
| Finder folder | Table | Upload of the whole tree | Auto (S3): `…aFinderFolderDroppedUploadsItsWholeTree` |
| Finder files | Breadcrumb | Upload into that folder | Auto (S3): `…finderFilesDroppedOnABreadcrumbUploadIntoThatFolder` |
| Finder files | Sidebar connection, bucket list | Refused | Auto (S3): `…finderFilesAreRefusedWhereNothingCanLand` |
| Folder or file from a Dock stack | Table | Upload of what was dragged; an earlier drag's items untouched | Auto (S3): `…aDragFromTheDockNeverActsOnTheItemsOfAnEarlierDrag`, `…aDragFromTheDockUploadsWhatWasDraggedNotAnEarlierDragsFiles`; for real: **Manual** |
| Another app's file promise (Photos, Mail, Safari image) | Table / folder row | Upload | **Manual** |
| Object | Folder row (same connection) | Move; nothing downloaded | Auto (S3): `…anObjectDroppedOnAFolderRowMovesThere` |
| Multi-selection (objects + folder) | Folder row | All move | Auto (S3): `…aMultiRowSelectionDroppedOnAFolderMovesTogether` |
| Object | Ancestor breadcrumb | Move up | Auto (S3): `…anItemDroppedOnABreadcrumbMovesUpToThatFolder` |
| Object | Its own folder (table or current crumb) | Refused | Auto (S3): `…itemsCannotBeDroppedWhereTheyAlreadyAre` |
| Folder | Itself / a folder inside it | Refused | Auto (S3): same test, and `DropRouterTests` |
| In-app drop the app can't confirm (its drag and the pasteboard disagree) | Any target | Nothing happens | Auto (S3): `…anInAppDropThatCantBeConfirmedDoesNothing`; `DropRoutingTests` |
| Object | Other window, other connection | Copy; source kept | Auto (S3): `…aDropIntoAWindowOnAnotherConnectionCopies` |
| Object | Bucket row (bucket list) | Move to that bucket's root | Auto (S3): `…anItemDroppedOnABucketRowMovesToThatBucketsRoot` |
| Object | Sidebar connection | Destination picker opens; nothing moves yet | Auto (S3): `…anItemDroppedOnASidebarConnectionAsksWhereToPutIt` |
| Bucket | Folder (other connection) | Bucket's contents copied in | Auto (S3): `OperationsIntegrationTests.copiesAWholeBucketsContents` (the transfer a drop starts) |
| Any | Hold over a folder row | Folder opens (spring-loading) | Auto (S3): `…holdingADragOverAFolderOpensIt` |
| Any | Hold over a sidebar connection | Window switches to it | Auto (S3): `…holdingADragOverAConnectionSwitchesToIt` |
| Any | Hold over a breadcrumb | Navigates there | **Manual** |
| With ⌥ / ⌘ held | Any target | ⌥ forces copy, ⌘ forces move | Decision: Auto (`DropRouterTests`); the live key state: **Manual** |
| Cursor badge and highlight | Any target | Badge shows move/copy/forbidden; target highlights | Proposal: Auto (asserted in the tests above); the drawing: **Manual** |

How the drag tests work: `DragHarness` hosts the real `SidebarView` and `BrowserView` in an
offscreen window. It takes drag data from the table exactly as AppKit does at drag start, and
sends drops to the same views AppKit would. What it can't reach is AppKit's mouse tracking in
between and Finder's own side of a promise. Those are covered by the manual checklist below.

## File operations

| Operation | Entry point (UI) | Test |
|---|---|---|
| List buckets / folders, open, back, forward, enclosing folder | Sidebar, double-click, toolbar, Go menu | Auto (S3): `OperationsIntegrationTests.browsesBucketsFoldersAndBack`; `BrowserNavigationTests` |
| New folder | Toolbar, File ▸ New Folder (⇧⌘N) | Auto (S3): `…aNewFolderAppearsInTheListing` |
| Upload files / folders | Toolbar, File ▸ Upload… (⌘U), drops | Auto (S3): `…uploadsAFile`, `…uploadsAFolderTree` |
| Overwrite prompt: Replace / Skip / Cancel | Upload, copy, move | Auto (S3): `…anUploadThatWouldOverwriteAsksThenReplaces`, `…skippingConflictsUploadsOnlyTheRest`, `…cancellingAConflictPromptWritesNothing`, `…aCopyOverExistingObjectsAsksFirst` |
| Download object / folder to Downloads | Context menu ▸ Download | Auto (S3): `…downloadsAnObjectAndAFolderToDownloads` |
| Quick Look | Space, double-click an object | Auto (S3): `…previewDownloadsTheObjectForQuickLook` (download); panel itself: **Manual** |
| Rename object / folder | Context menu ▸ Rename… | Auto (S3): `…renamesAnObject`, `…renamesAFolderWithEverythingInIt` |
| Move within a bucket | Context menu ▸ Move to…, drops | Auto (S3): `…movesObjectsAndFoldersWithinABucket`, `…movesUpOutOfAFolder` |
| Move to another bucket | Drops | Auto (S3): `…movesToAnotherBucketOnTheSameConnection` |
| Copy to another connection | Context menu ▸ Copy to Another Connection…, drops | Auto (S3): `…copiesToAnotherConnectionKeepingTheSources` |
| Move to another connection | Drop with ⌘ | Auto (S3): `…movesToAnotherConnectionRemovingTheSources` |
| Copy within a connection | Drop with ⌥, picker | Auto (S3): `…copiesWithinTheSameConnection` |
| Copy a whole bucket | Context menu on a bucket, drops | Auto (S3): `…copiesAWholeBucketsContents` |
| Delete objects / folders | Context menu ▸ Delete, ⌫ | Auto (S3): `…deletesObjectsAndFoldersRecursively` |
| Large files (multipart upload, ranged/resumed download, multipart copy) | Any transfer | Auto: `MultipartUploadTests`, `ResumeRangeTests`, `MultipartCopyTests` (planning); end to end: **Manual** |
| Transfers list: cancel, retry, clear, reveal | Transfers popover | Queue and retry logic: Auto (`TransferQueueTests`); the popover: **Manual** |
| Copy name / key / S3 URI | Context menu | **Manual** |
| Inspector metadata | Inspector | Headers: Auto (`ObjectHeadersTests`, `uploadsAFile` checks content type); the panel: **Manual** |
| Connections: add, edit, duplicate, remove, test, Go to Root | Sidebar, editor sheet | Decoding and storage: Auto (`Connection*Tests`, `SessionPoolTests`); the editor: **Manual** |

## Manual checklist

Run once against a real account after a change to drag and drop or transfers. Each step takes
seconds.

1. Drag a `.txt`, a `.jpg`, and a folder from the table to the Desktop. Each arrives with its
   own name (no doubled extension) and its real contents, and each shows as a row in the
   transfers list while it downloads.
2. Drag a file and a folder from Finder onto the table, onto a folder row, and onto a
   breadcrumb. Each uploads where it was dropped.
3. Drag an image out of Photos (or an attachment out of Mail) onto the table. It uploads.
3a. Drag a folder out of the app to Finder. Then drag a *different* folder from the Downloads stack
    in the Dock onto the table. The Dock folder uploads, and the first folder stays where it was.
4. Drag a row onto a folder row. It moves, and no download row appears in the transfers list.
   Repeat holding ⌥ (it copies), and with two windows on different connections (it copies).
5. Hold a drag over a folder row, a breadcrumb, and a sidebar connection. Each opens after a
   moment. The cursor badge shows move, copy, or forbidden, and the target highlights.
6. Press space on an object. Quick Look shows it.

## Open questions

- **Dragging a bucket onto a folder of the same connection moves it.** Same-connection drops
  move by default. For a bucket, a move empties the bucket into the folder. Finder copies a disk
  dragged onto a folder, and a copy is probably the safer default for buckets too.
- **Only a folder row's Name cell takes drops.** Dropping on the same row's Size or Date column
  lands in the folder shown instead of in that folder.
