import test from "node:test"
import assert from "node:assert/strict"
import {clampScale, computeFitTransform} from "./journey_graph.js"

test("clampScale bounds zoom within [0.45, 2.25]", () => {
  assert.equal(clampScale(0.1), 0.45)
  assert.equal(clampScale(3.5), 2.25)
  assert.equal(clampScale(1.15), 1.15)
  assert.equal(clampScale(NaN), 1)
})

test("computeFitTransform centers graph and scales down oversized canvases", () => {
  const fit = computeFitTransform(800, 600, 1600, 800, 24)
  assert.ok(fit.scale <= 0.5 && fit.scale >= 0.45)
  assert.ok(Number.isFinite(fit.x) && Number.isFinite(fit.y))

  const small = computeFitTransform(1200, 800, 600, 300, 24)
  assert.equal(small.scale, 1)
  assert.equal(small.x, 300)
})
