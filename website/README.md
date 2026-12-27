# Dowse website

Plain files, no build step. Upload this folder to any static host.

- **Downloads:** `./publish.sh mac`, `./publish.sh android` or `./publish.sh iphone <TestFlight link>`. Each checks the app, copies it to `download/` and switches its button on. Until then the page says "Coming soon". For the Mac, always give the full path of the DMG in `~/Developer/Dowse-Release/final/`.
- **Web address:** if it changes, replace `https://dowse-mac.vercel.app/` in `index.html`, `privacy.html`, `robots.txt` and `sitemap.xml`.
- **Put changes online:** run `vercel deploy --prod` in this folder. Then download each file from the live site and compare `shasum -a 256` with the original.
- **What the page says about devices:** the Mac, iPhone and Android cards and the questions "Which Macs does it work on?" and "What is different on an Intel Mac?" in `index.html`, and the small note under the main buttons in `site.js`. Change them all when support changes.
- **Everything else about the project:** the full guide is `AGENTS.md` on branch `v1.1`.
- **Look at it here:** `python3 -m http.server 4173` in this folder, then open http://localhost:4173

Icons are from [Lucide](https://lucide.dev) (ISC licence). The GitHub mark is from Simple Icons (CC0). The stone and gold pictures were made with an image generator (Recraft).
