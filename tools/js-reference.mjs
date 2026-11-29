// Dumps a reference run of the original JavaScript algovivo3d as JSON, so the Swift port
// can be compared step by step. Run with macOS JavaScriptCore (no node needed):
//   tools/make-reference.sh
import System from "../../algovivo3d/src/algovivo3d/System.js";
import Cpg from "../../algovivo3d/src/algovivo3d/control/Cpg.js";
import { quadruped, blob, placeOnGround } from "../../algovivo3d/src/algovivo3d/creatures.js";
import GAITS from "../../algovivo3d/demo/gaits.js";

const arr = a => Array.from(a);
const out = {};

const c = placeOnGround(quadruped());
out.mesh = {
  pos: arr(c.pos), tets: c.tets, muscles: c.muscles,
  groups: c.groups.map(g => ({ name: g.name, muscleIds: g.muscleIds })),
  faces: arr(c.faces)
};
const b = blob({ size: 2 });
out.blob = { pos: arr(b.pos), tets: b.tets, muscles: b.muscles, faces: arr(b.faces) };

out.runs = {};
for (const gait of ["evolved", "sprint", "trot"]) {
  const cr = placeOnGround(quadruped());
  const system = new System();
  system.set({ pos: cr.pos, tets: cr.tets, muscles: cr.muscles });
  const cpg = new Cpg({ system, creature: cr, params: JSON.parse(JSON.stringify(GAITS[gait])) });
  const snaps = {}, iters = [], centroids = [];
  const keep = new Set([1, 2, 5, 10, 30, 31, 40, 60, 100, 230]);
  for (let s = 1; s <= 230; s++) {
    if (s <= 30) system.a.fill(1); else cpg.step();
    system.step();
    iters.push(system.lastOptimIters);
    centroids.push(system.centroid());
    if (keep.has(s)) snaps[s] = { pos: arr(system.pos), vel: arr(system.vel), a: arr(system.a) };
  }
  out.runs[gait] = { snaps, iters, centroids };
}
print(JSON.stringify(out));
