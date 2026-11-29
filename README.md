# algovivo3d coevo

Soft bodies and their muscle rhythms, evolved together. A Swift + Metal research app built on the
physics of [algovivo3d](https://github.com/AtsuyaTsuchida/algovivo3d).

![the app after 120 generations](shots/ui.png)

## What it does

- **Physics.** The same simulator as algovivo3d. Each step is a backward-Euler energy
  minimisation over these terms:
  - inertia;
  - neo-Hookean tetrahedra;
  - muscles;
  - gravity, collision and friction.

  It is checked bit for bit against the JavaScript original (`--self-test`).
- **Genome.** One genome holds the body and its controller.
  - Body: a 6×4×4 grid of cells. Each cell is empty, passive tissue, or tissue with a
    muscle along x, y or z. The occupied cells must form one face-connected piece.
  - Controller: one phase per muscle cell, plus one frequency and one amplitude shared by
    the whole body. Activation follows the original CPG law.

  Mutation can do any of these:
  - add or remove a cell;
  - change a cell's type;
  - shift a phase;
  - change the frequency or the amplitude.

  So shape and control change together.
- **Fitness.** Horizontal distance walked in 200 steps (6.6 s) after 30 steps of settling.
- **Evolution.** (μ+λ) = (16+32) with tournament selection.
  - At most 2 survivors may share a body shape. Without that limit the whole population
    collapses onto one body within about 100 generations.
  - Episodes run in parallel on all cores but two.
  - A run is reproducible from its seed on any number of cores, and a saved run resumes
    exactly.

## Running it

```bash
./build.sh
```

```bash
open build/Coevo.app
```

The window opens with evolution paused. Space (or **run**) starts it.

The panel shows the fitness curve and the champion walking live. You can also watch any
survivor by rank, and save or open runs.

Command line (`build/Coevo.app/Contents/MacOS/Coevo`):

| | |
|---|---|
| `--self-test` | physics vs JS, genome validity, evolution determinism, save/resume |
| `--evolve 150 --seed 2 --out runs/seed2.json` | headless run, one line per generation |
| `--open runs/seed2.json` | open the window on a saved run |
| `--shot RUN.json:RANK:STEP:PATH[,...]` | render a survivor after STEP physics steps |
| `--ui-shot PATH` | drive every panel control offscreen and render the window |

## First results

These are 150 generations, 4848 episodes, about 30–60 s each on an M-series Mac.

| seed | best distance | champion |
|---|---|---|
| 1 | 13.37 m | 8 cells, 8 muscles |
| 2 | 12.74 m | 15 cells, 14 muscles |
| 3 | 13.93 m | 6 cells, 6 muscles |

The hand-designed algovivo3d quadruped walks 12.7 m in the same time.

Small bodies dominate. A new limb starts out uncoordinated and loses to a tuned small body
before its phases can catch up.

## Where to go next

- **Protect morphological innovation.** Give a changed body a few generations to tune its
  controller before it has to compete (age-layered or speciated populations).
- **Indirect encodings.** A CPPN or developmental rule gives symmetric, repeated limbs
  instead of independent cells.
- **Quality diversity.** MAP-Elites over size × muscle count × height, to map what body
  plans can do instead of keeping one winner.
- **Richer worlds.** Slopes, steps and turning targets, which make shape matter more.
- **Closed-loop control.** Sense contact or body pose instead of a fixed open-loop rhythm.

## License

MIT. See [LICENSE](LICENSE) for the algovivo / algovivo3d credit.
