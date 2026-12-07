# Photo Edit · Seedream 5.5 (no VM needed)

A cut-down copy of the phone edit page (`tools/rv6-mobile/edit.html`) that talks to
Atlas Cloud's **Seedream 5.5 Edit** (`bytedance/seedream-v5.5/edit`) straight from the
browser, so it works while the GPU VM is off. Same dark phone layout, two modes:

- **✨ Edit:** 1 to 10 pictures (picture 1 is edited, the rest are references), a prompt,
  size, JPEG/PNG, background auto/opaque/transparent, 1 to 4 variations. Each result has
  *Edit this* (it becomes picture 1, sent to Atlas by its URL), *Add as reference* and
  *Open full size*.
- **✂️ Lift people → new picture:** step 1 is the same ✂️ Lift as the VM page
  (`lift.js`, copied here): tap people in one or more photos to lift them out and arrange
  them into a new picture. It runs on the device with MediaPipe (models load from the
  CDN the first time, about 9 MB). Without the VM it skips SAM's one-person refinement
  and 🧹 Remove; ↻ Turn uses Seedream 5.5 directly. Step 2 sends the picture (plus any
  extra ones) to Seedream 5.5 with a description of the new image.

Defaults: size *Match photo's shape · 2K* (the 2K preset closest to picture 1, since
Seedream doesn't follow the input's shape by itself), JPEG, background Auto, 1 variation.
Photos are scaled to 2560 px on the long side before sending; pictures with transparency
stay PNG. Your choices, prompts and the last 24 results are remembered in the browser.

## Your Atlas key

You paste it at the top of the page. It's kept only in that browser's localStorage and
sent with each request. It's never in this repo or in the worker.

## Files

- `seedream-edit.html`: **the one file to use.** Everything is inside it, Lift included.
  Open it in Chrome, Safari or Edge on a computer, or host it anywhere static.
- `worker.js`: the same page plus a relay to Atlas, as one Cloudflare Worker.
- `index.html`, `lift.js`, `worker.src.js`: the sources; `build-worker.py` builds the two
  files above from them.

## Opening it on the phone

An HTML file opened from the iPhone Files app doesn't run its scripts, so the page needs
an address:

1. **GitHub Pages or any static host:** put `seedream-edit.html` there as `index.html`.
   It calls `api.atlascloud.ai` directly. If Atlas refuses calls from web pages, the page
   says "the browser couldn't reach Atlas Cloud"; then use the worker, or deploy it and
   put its address under *Relay*.
2. **Cloudflare Worker (free):** serves the page *and* relays its Atlas calls from the
   same address, so Atlas can't refuse them.
   1. dash.cloudflare.com → Workers & Pages → Create → Create Worker → name it
      (e.g. `seedream`) → Deploy.
   2. Edit code → replace everything with the contents of `worker.js` → Deploy.
   3. Open `https://seedream.<your-subdomain>.workers.dev/` on the phone.

Either way: Share → Add to Home Screen makes it open like an app. Paste the Atlas key once.

The worker forwards only `generateImage`, `prediction/{id}` and `uploadMedia` to
`https://api.atlascloud.ai`, with the key the page sent; everything else gets 404.

## Changing the page

Edit `index.html`, `lift.js` or `worker.src.js`, then rebuild `seedream-edit.html` and `worker.js`:

```
python3 build-worker.py
```
