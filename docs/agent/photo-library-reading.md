# Reading The Photo Library

`/media/photo-library` reads Apple Photos through PhotoKit, on macOS and iOS: it lists assets, writes
the original bytes of their resources to files, and reports what changed since a saved token.

## Access

Reading needs `(. PhotoLibraryLevel read-write)`. A read never asks for it: without it, every read
raises a `PhotoLibraryError` of kind `denied`. Call `request-photo-library-access` first, at a moment
the user expects a prompt. An app bundle also needs a `photo-library-usage` text on its `MacApp` or
`IOSApp`.

With `limited` access, reads see only the assets the user chose.

## Keeping A Copy In Step

```brix
(import /media/photo-library)
(import /os/path)

(fn-do + first-scan String (?! PhotoLibraryError)
  (param folder Path)
  (let token (call (. PhotoLibrary change-token)))
  (for (in asset (call (. PhotoLibrary assets)))
    (call copy-asset asset folder)
  )
  (return token)
)

(fn-do + catch-up String (?! PhotoLibraryError)
  (param token String)
  (param folder Path)
  (let changes (catch (call (. PhotoLibrary changes-since) token)))
  (match changes
    (case (: problem PhotoLibraryError)
      (throw problem (if (!= (. problem kind) (. PhotoLibraryErrorKind expired))))
      (return (call first-scan folder))
    )
    (case (: found PhotoLibraryChanges)
      (for (in asset (call (. PhotoLibrary assets-by-id) (++ (. found added) (. found changed))))
        (call copy-asset asset folder)
      )
      (return (. found token))
    )
  )
)

(fn-do _ copy-asset _ (?! PhotoLibraryError)
  (param asset PhotoAsset)
  (param folder Path)
  (let name (call (. "-" join) (call (. asset id split) "/")))
  (for (in resource (. asset resources))
    (call (. PhotoLibrary write-resource) (. asset id) resource (/ folder (str name "-" (. resource position) "-" (. resource filename))))
  )
)
```

- **Take the token before the scan** and save it once the scan is stored. Changes made during the
  scan are then reported again rather than missed.
- **Store `added` and `changed` the same way**, replacing what is there. An asset the scan already
  saw can come back as `added`. `deleted` can name an asset the copy never held.
- **`expired`** means the token no longer reaches back far enough, or cannot be read. Scan again from
  the start, and find deletions by comparing ids once the scan ends without an error.
- **`unavailable`** means the library's disk is not mounted or the library is being switched. Reads
  raise it instead of listing nothing, so an absent library never looks empty.
- **Memory.** `assets` and `assets-by-id` read 200 assets at a time, as the loop asks for them.
  `(:includes-resources false)` skips each asset's resources, which take a query of their own.

## What An Asset Holds

`id` is PhotoKit's local identifier, which is stable within one library. `created`, `modified` and
the time of `location` are whole seconds in UTC. PhotoKit gives no time zone.

| Asset | Resources |
| --- | --- |
| Photo or video | `photo` or `video` |
| Live Photo | `photo` and `paired-video` |
| RAW and JPEG | `photo` and `alternate-photo` |
| Edited | The originals, `adjustment-data`, and the result as `full-size-photo`, `full-size-video` or `full-size-paired-video` |

A resource of a kind this list lacks keeps its number, so copy every resource rather than only those
with a name.

## Writing A Resource

`write-resource` replaces the file at its path only once every byte has arrived. It downloads from
iCloud unless `allows-download` is false, and then raises `offline` for a resource that is not on this
Mac; no connection raises `offline` too. `progress` receives a `PhotoReadProgress`: `downloaded` runs
from 0 to 1 for a download, and `written` counts bytes. To stop, cancel the task that called it. The
request then ends, and the partial file is deleted.

## Limits

- Reads ask for hidden assets, but Apple documents that from iOS 16 PhotoKit withholds them while the
  Hidden album requires authentication, which is the default. Expect the same on macOS until a run
  shows otherwise. Hiding an asset can then look like deleting it.
- Assets in Recently Deleted and in shared albums are not listed.
- Only the system photo library can be read.
