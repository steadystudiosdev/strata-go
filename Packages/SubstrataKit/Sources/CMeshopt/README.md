# CMeshopt

The decoding half of [meshoptimizer](https://github.com/zeux/meshoptimizer) 0.23, used under
its MIT licence (see `LICENSE.md`). Copied from the copy in glare-core (`meshoptimizer/src`,
cloned from meshoptimizer master on 10 May 2025), so it matches what Substrata servers encode
meshes with.

`simplifier.cpp` is from the meshoptimizer 0.23 release (tag `v0.23`), unchanged: glare-core's
copy wasn't to hand. `MeshSimplify` uses `meshopt_simplifySloppy` and `meshopt_simplifyScale`
from it to make the coarse far-away chunk models. The header also declares
`meshopt_simplifyPrune`, which that release doesn't have: don't call it.

Of the rest, only `meshoptimizer.h`, `vertexcodec.cpp`, `indexcodec.cpp` and `vertexfilter.cpp` are here:
`BatchedMesh.decode` uses `meshopt_decodeIndexBuffer`, `meshopt_decodeVertexBuffer` and
`meshopt_decodeFilterExp`. (It has its own octahedral filter, because meshoptimizer's SIMD one
is approximate and differs between Intel and ARM.) The files are unchanged. To update,
copy those four files from a newer release and run the tests.
