# Photo Edit · Seedream 5.5 (no VM needed)

A cut-down copy of the phone edit page (`tools/rv6-mobile/edit.html`) that talks to
Atlas Cloud's **Seedream 5.5 Edit** (`bytedance/seedream-v5.5/edit`) straight from the
browser, so it works while the GPU VM is off. Same dark phone layout, two modes:

- **✨ Edit:** 1 to 10 pictures (picture 1 is edited, the rest are references), a prompt,
  size, JPEG/PNG, background auto/opaque/transparent, 1 to 4 variations. Each result has
  *Edit this* (it becomes picture 1, sent to Atlas by its URL), *Add as reference* and
  *Open full size*.
- **✂️ Lift people → new picture:** step 1 cuts people out of your photos, step 2 sends
  the cut-outs to Seedream 5.5 with a description of the new picture. **Step 1 is a
  stub** until the people-lift API is wired in: see `liftPeople()` in `index.html`
  (marked `TODO(people-lift API)`). Step 2 works now with cut-outs you add yourself.

Defaults: size *Match photo's shape · 2K* (the 2K preset closest to picture 1, since
Seedream doesn't follow the input's shape by itself), JPEG, background Auto, 1 variation.
Photos are scaled to 2560 px on the long side before sending; pictures with transparency
stay PNG. Your choices, prompts and the last 24 results are remembered in the browser.

## Your Atlas key

You paste it at the top of the page. It's kept only in that browser's localStorage and
sent with each request. It's never in this repo or in the worker.

## Opening it on the phone

The page is one HTML file. Two ways to run it:

1. **Cloudflare Worker (recommended, free):** `worker.js` serves the page *and* relays
   its three Atlas calls from the same address, so the browser never makes a cross-site
   call that Atlas could refuse.
   1. dash.cloudflare.com → Workers & Pages → Create → Create Worker → name it
      (e.g. `seedream`) → Deploy.
   2. Edit code → replace everything with the contents of `worker.js` → Deploy.
   3. Open `https://seedream.<your-subdomain>.workers.dev/` on the phone, Share → Add to
      Home Screen, paste the Atlas key once.
2. **Any static host** (e.g. the VM next to edit.html): open `index.html`. It calls
   `api.atlascloud.ai` directly. If Atlas refuses calls from web pages, the page says
   "the browser couldn't reach Atlas Cloud"; then deploy the worker and put its address
   under *Relay*.

The worker forwards only `generateImage`, `prediction/{id}` and `uploadMedia` to
`https://api.atlascloud.ai`, with the key the page sent; everything else gets 404.

## Changing the page

Edit `index.html` (and `worker.src.js` for the relay), then rebuild the paste-in file:

```
python3 build-worker.py
```
