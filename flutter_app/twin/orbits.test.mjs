// The browser and the server must agree on where every satellite is.
// The expected values are written by backend/scripts/app_fixtures.py.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import { Observer, circle, ground, parse, position, reach, speed, sun } from './orbits.js';

const read = (path) => readFileSync(new URL(path, import.meta.url), 'utf8');
const sats = parse(read('../../backend/data/kuiper_snapshot.csv'));
const expected = JSON.parse(read('../test/fixtures/orbits.json'));

test('positions and directions match the server', () => {
  assert.equal(sats.length, expected.count);
  assert.equal(sats.filter((s) => s.operating).length, expected.operating);
  const here = new Observer(expected.lat, expected.lon);
  for (const want of expected.satellites) {
    const sat = sats.find((s) => s.id === want.id);
    const p = position(sat, want.time * 1000);
    p.forEach((v, i) => assert.ok(Math.abs(v - want.position[i]) < 0.1, `${want.id} ${v}`));
    const look = here.look(p);
    assert.ok(Math.abs(look.elevation - want.elevation) < 0.01);
    assert.ok(Math.abs(look.range - want.range) < 0.1);
    assert.ok(Math.abs(ground(p).altitude - want.altitude) < 0.1);
    assert.ok(Math.abs(speed(sat, want.time * 1000) - want.speed) < 0.001);
  }
});

test('the sun is over the right place', () => {
  const june = sun(Date.UTC(2026, 5, 21, 12));
  assert.ok(Math.abs(june.lat - 23.44) < 0.05 && Math.abs(june.lon) < 1);
  assert.ok(Math.abs(sun(Date.UTC(2026, 2, 20, 14, 46)).lat) < 0.05);
});

test('a satellite at the edge of the circle sits at the angle limit', () => {
  const edge = circle(34, -118, reach(630, 25))[20];
  const up = new Observer(...edge);
  const over = new Observer(34, -118).position.map((v) => v * (1 + 630 / 6378.137));
  assert.ok(Math.abs(up.look(over).elevation - 25) < 0.3);
});
