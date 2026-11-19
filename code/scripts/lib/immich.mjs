// Immich API client for the build script.
//
// All calls authenticated with the IMMICH_API_KEY env var via the
// x-api-key header. Base URL from IMMICH_URL. Endpoints used:
//   GET  /api/albums                          -> list albums
//   POST /api/search/metadata {albumIds}      -> an album's assets, paged
//   GET  /api/faces?id={assetId}              -> face boxes on one asset
//   GET  /api/assets/{id}/thumbnail?size=preview -> ~1920px preview JPEG
//   GET  /api/assets/{id}/original            -> the original file
//
// Written to work on Immich v2 and v3. v3 removed `assets` from album
// responses and face boxes from asset `people`, which is why album contents
// come from search and faces from /api/faces (both exist on v2 as well).
// The API key needs asset.read, album.read, face.read, asset.view and
// asset.download.
//
// The build script is the only Immich consumer for now; nothing in the
// React app touches Immich directly (album selection happens against the
// manifest's albums[] array that we build here).

import { writeFile } from 'node:fs/promises'

function authHeaders(apiKey) {
  return { 'x-api-key': apiKey, Accept: 'application/json' }
}

async function jsonOrThrow(res, what) {
  if (!res.ok) {
    const text = await res.text().catch(() => '')
    throw new Error(`immich ${what} HTTP ${res.status}: ${text.slice(0, 200)}`)
  }
  return res.json()
}

// List all albums on the server. Each entry: { id, albumName, assetCount }.
// We map to a smaller shape with the field names we use elsewhere.
export async function listAlbums({ baseUrl, apiKey }) {
  const res = await fetch(`${baseUrl}/api/albums`, {
    headers: authHeaders(apiKey),
  })
  const data = await jsonOrThrow(res, 'listAlbums')
  return data.map((a) => ({
    id: a.id,
    name: a.albumName || '(untitled album)',
    count: a.assetCount || 0,
  }))
}

// Fetch one album's full asset list. Returns the raw Immich asset objects
// (with exifInfo) so the build script can read whatever fields it needs
// (exifInfo, type, width/height, dates, originalFileName for the
// art-metadata placard join, etc.). Trashed assets are excluded by search.
//
// Visibility differs by server version when it is omitted: v2 returns
// timeline assets only, v3 returns everything but locked, including the
// hidden video halves of Live Photos (callers drop those as non-images; seen
// 2026-11-17, 15 in the 2019 album). No album holds
// archived photos today (checked 2026-11-17); if one ever does, v2 would
// leave them out where the old album endpoint included them.
//
// Throws on a response without the expected shape, so an API change shows up
// as a failed build instead of a manifest with silently empty albums.
export async function listAlbumAssets({ baseUrl, apiKey, albumId }) {
  const out = []
  let page = 1
  while (page) {
    const res = await fetch(`${baseUrl}/api/search/metadata`, {
      method: 'POST',
      headers: { ...authHeaders(apiKey), 'Content-Type': 'application/json' },
      body: JSON.stringify({ albumIds: [albumId], page, size: 1000, withExif: true }),
    })
    const data = await jsonOrThrow(res, `listAlbumAssets(${albumId})`)
    const items = data?.assets?.items
    if (!Array.isArray(items)) {
      throw new Error(`immich listAlbumAssets(${albumId}): no assets.items in the search response`)
    }
    out.push(...items)
    const next = Number(data.assets.nextPage)
    page = next > page ? next : null
  }
  return out
}

// Fetch a single asset by ID (exifInfo and the rest of the asset fields).
// Face boxes are not here on v3; use getAssetFaces.
export async function getAsset({ baseUrl, apiKey, assetId }) {
  const res = await fetch(`${baseUrl}/api/assets/${assetId}`, {
    headers: authHeaders(apiKey),
  })
  return jsonOrThrow(res, `getAsset(${assetId})`)
}

// Face boxes on one asset, for Smart Faces cropping. Returns the faces that
// are assigned to a person, matching what asset.people[].faces held before
// v3 (unassigned faces were never used). Each has imageWidth/imageHeight and
// boundingBoxX1/Y1/X2/Y2.
export async function getAssetFaces({ baseUrl, apiKey, assetId }) {
  const res = await fetch(`${baseUrl}/api/faces?id=${encodeURIComponent(assetId)}`, {
    headers: authHeaders(apiKey),
  })
  const data = await jsonOrThrow(res, `getAssetFaces(${assetId})`)
  if (!Array.isArray(data)) throw new Error(`immich getAssetFaces(${assetId}): not a list`)
  return data.filter((f) => f && f.person)
}

// Download the preview-sized thumbnail (~1920px) for an asset to disk.
// Returns the byte size written.
export async function downloadPreview({ baseUrl, apiKey, assetId, outPath }) {
  const url = `${baseUrl}/api/assets/${assetId}/thumbnail?size=preview`
  const res = await fetch(url, { headers: { 'x-api-key': apiKey } })
  if (!res.ok) {
    const text = await res.text().catch(() => '')
    throw new Error(`immich preview ${assetId} HTTP ${res.status}: ${text.slice(0, 120)}`)
  }
  const buf = Buffer.from(await res.arrayBuffer())
  await writeFile(outPath, buf)
  return buf.length
}

// Download the full original file for an asset to disk. Used for art assets,
// which the build then downscales to ~4K locally (the preview is only ~1920px
// while the TV is 4K and shows art uncropped). Returns the byte size written.
export async function downloadOriginal({ baseUrl, apiKey, assetId, outPath }) {
  const url = `${baseUrl}/api/assets/${assetId}/original`
  const res = await fetch(url, { headers: { 'x-api-key': apiKey } })
  if (!res.ok) {
    const text = await res.text().catch(() => '')
    throw new Error(`immich original ${assetId} HTTP ${res.status}: ${text.slice(0, 120)}`)
  }
  const buf = Buffer.from(await res.arrayBuffer())
  await writeFile(outPath, buf)
  return buf.length
}
