Real esbuild output for the local projects E2E (`UILocalPageErrorTests`): `src/app.js` with its inline source map,
built from `src/App.tsx` with esbuild 0.27.0:

    esbuild src/App.tsx --format=esm --sourcemap=inline --target=es2020 --outfile=src/app.js

The throw is on `app.js` line 2; its map says `App.tsx` line 5.
