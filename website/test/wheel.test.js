import assert from "node:assert/strict";
import { test } from "node:test";
import { stripTypeScriptTypes } from "node:module";
import { readFile } from "node:fs/promises";

// Node 22 does not import .ts without a flag, so strip the types here.
const source = await readFile(new URL("../src/scripts/wheel-data.ts", import.meta.url), "utf8");
const wheel = await import(`data:text/javascript,${encodeURIComponent(stripTypeScriptTypes(source))}`);

test("a swipe picks the tile it points at", () => {
  for (const count of [2, 6, 8, 12, 16])
    for (let index = 0; index < count; index += 1) {
      const angle = (wheel.slotAngle(index, count) * Math.PI) / 180;
      assert.equal(wheel.slotTowards(Math.cos(angle), Math.sin(angle), count), index, `${index} of ${count}`);
    }
});

test("the lens turns the short way round", () => {
  assert.equal(wheel.nearestAngle(315, 0), 360);
  assert.equal(wheel.nearestAngle(0, 315), -45);
  assert.equal(wheel.nearestAngle(720, 45), 765);
});

test("every wheel a tile opens exists and has two to sixteen tiles", () => {
  for (const [id, { tiles }] of Object.entries(wheel.wheels)) {
    assert.ok(tiles.length >= 2 && tiles.length <= 16, id);
    for (const tile of tiles) if (tile?.opens) assert.ok(wheel.wheels[tile.opens], `${id} opens ${tile.opens}`);
  }
});

test("the HUD map puts the current wheel in the middle at full size", () => {
  const { x, y, scale } = wheel.project(0, 0);
  assert.deepEqual([x, Math.abs(y), scale], [0, 0, 1]);
  assert.ok(wheel.project(1, 0).scale < 1);
  for (const { wheel: id } of wheel.map) assert.ok(wheel.wheels[id], id);
});
