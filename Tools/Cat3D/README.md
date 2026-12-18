# 3D cat tools

Command-line tools for the 3D cat photographer (`Resources/Cat.usdz` and `Resources/CatSquish.bin`).
They aren't part of the app build. Build each with `swiftc -O <file>.swift -o <name>`.

## process.swift: clean up a scan

An Object Capture scan of a toy standing on a table includes a bit of the table, and has no bottom.

```
process <scan.usdz> <bottomPhoto.png> <diffuse.png> <normal.png> <out.usdz> <cutY> <drop> <innerFrac>
```

- Cuts the scan at `y = cutY` (in the scan's units, metres), which removes the floor.
- Keeps the largest connected piece.
- Closes the bottom with a rounded base, `drop` below the cut and shrinking to `innerFrac` of the cut's
  radius. The base is textured with a photo of the toy's underside, blended into the colours of the
  sides at the rim.
- Writes one mesh with one material and a single texture atlas, with its base at `y = 0`.

`diffuse.png` and `normal.png` are the scan's own textures (unzip the USDZ to get them; 1024 px is plenty).
The bundled cat used `cutY 0.0068`, `drop 0.006`, `innerFrac 0.55`.

## squishsim.swift: bake the squish

```
squishsim <Cat.usdz> <CatSquish.bin>
```

A soft-body simulation of a hand crushing the cat, after Matthias Müller's Ten Minute Physics
(XPBD, and embedding a detailed mesh in a coarse simulation mesh):

- The cat is voxelised into a lattice of cubes, five tetrahedra each, with edge and volume constraints.
- A hand made of capsules closes round it: the palm behind, four fingers round the viewer's left side,
  the thumb round the right. It holds, then lets go.
- Memory foam: under load the rest shape creeps towards the squeezed one, and afterwards it slowly
  creeps back, so the cat stays lumpy for a few seconds after the hand opens.

It writes how far each lattice node moved at 21 keyframes, from the flash to 3.6 s after it. The app
turns those into SceneKit morph targets and plays them back. Re-run it whenever `Cat.usdz` changes. The
hand and timing are at the top of the file.
