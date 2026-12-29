// Satellite positions in the browser. The same method as backend/vehicle_intel/satellites.py, so
// that time can be scrubbed and sped up without asking the server. orbits.test.mjs checks that
// the two agree.
import { gstime, json2satrec, sgp4 } from 'satellite.js';

export const EARTH_KM = 6378.137;
const E2 = (1 / 298.257223563) * (2 - 1 / 298.257223563);
const MU = 398600.4418;
const RAD = Math.PI / 180;
const OPERATING = [575, 645];
const TEXT = ['OBJECT_NAME', 'OBJECT_ID', 'EPOCH', 'CLASSIFICATION_TYPE'];

/** Reads CelesTrak's CSV into { name, id, record, epoch, altitude, operating }. */
export function parse(csv) {
  const [head, ...lines] = csv.trim().split(/\r?\n/);
  const names = head.split(',');
  return lines.map((line) => {
    const cells = line.split(',');
    const row = Object.fromEntries(
      names.map((n, i) => [n, TEXT.includes(n) ? cells[i] : Number(cells[i])]));
    const motion = (row.MEAN_MOTION * 2 * Math.PI) / 86400;
    const altitude = Math.cbrt(MU / motion ** 2) - EARTH_KM;
    return {
      name: row.OBJECT_NAME, id: row.NORAD_CAT_ID, record: json2satrec(row),
      epoch: Date.parse(`${row.EPOCH.slice(0, 23)}Z`), altitude,
      operating: altitude >= OPERATING[0] && altitude <= OPERATING[1],
    };
  });
}

/** Earth-fixed position in km at a time in ms, or null. `angle` saves repeating the same sum. */
export function position(sat, ms, angle = gstime(new Date(ms))) {
  const r = sgp4(sat.record, (ms - sat.epoch) / 60000)?.position;
  if (!r || Number.isNaN(r.x)) return null;
  const c = Math.cos(angle), s = Math.sin(angle);
  return [c * r.x + s * r.y, -s * r.x + c * r.y, r.z];
}

export const turn = (ms) => gstime(new Date(ms));

export function speed(sat, ms) {
  const v = sgp4(sat.record, (ms - sat.epoch) / 60000)?.velocity;
  return v ? Math.hypot(v.x, v.y, v.z) : 0;
}

export function ground([x, y, z]) {
  const across = Math.hypot(x, y);
  let lat = Math.atan2(z, across * (1 - E2)), n = EARTH_KM;
  for (let i = 0; i < 4; i++) {
    n = EARTH_KM / Math.sqrt(1 - E2 * Math.sin(lat) ** 2);
    lat = Math.atan2(z + n * E2 * Math.sin(lat), across);
  }
  return { lat: lat / RAD, lon: Math.atan2(y, x) / RAD, altitude: across / Math.cos(lat) - n };
}

export class Observer {
  constructor(lat, lon) {
    const [sa, ca, so, co] = [Math.sin(lat * RAD), Math.cos(lat * RAD), Math.sin(lon * RAD),
      Math.cos(lon * RAD)];
    const n = EARTH_KM / Math.sqrt(1 - E2 * sa * sa);
    this.position = [n * ca * co, n * ca * so, n * (1 - E2) * sa];
    this.axes = [[-so, co, 0], [-sa * co, -sa * so, ca], [ca * co, ca * so, sa]];
  }

  look(p) {
    const d = p.map((v, i) => v - this.position[i]);
    const range = Math.hypot(...d);
    const [e, n, u] = this.axes.map((a) => a[0] * d[0] + a[1] * d[1] + a[2] * d[2]);
    return {
      elevation: Math.asin(u / range) / RAD, azimuth: (Math.atan2(e, n) / RAD + 360) % 360, range,
    };
  }
}

/** How far over the ground, as an angle, a satellite can be and still be above `elevation`. */
export function reach(altitude, elevation) {
  const e = elevation * RAD;
  return Math.acos((EARTH_KM / (EARTH_KM + altitude)) * Math.cos(e)) - e;
}

/** Where the sun is overhead, good to about a hundredth of a degree. */
export function sun(ms) {
  const d = ms / 86400000 - 10957.5;
  const g = (357.529 + 0.98560028 * d) * RAD;
  const l = (280.459 + 0.98564736 * d + 1.915 * Math.sin(g) + 0.02 * Math.sin(2 * g)) * RAD;
  const tilt = 23.439 * RAD;
  const right = Math.atan2(Math.cos(tilt) * Math.sin(l), Math.cos(l));
  const lon = (right - turn(ms)) / RAD;
  return { lat: Math.asin(Math.sin(tilt) * Math.sin(l)) / RAD, lon: ((lon + 540) % 360 + 360) % 360 - 180 };
}

/** A circle on the ground: points `angle` radians away from a place. */
export function circle(lat, lon, angle, steps = 96) {
  const la = lat * RAD, lo = lon * RAD;
  return Array.from({ length: steps + 1 }, (_, i) => {
    const b = (i / steps) * 2 * Math.PI;
    const y = Math.asin(Math.sin(la) * Math.cos(angle) + Math.cos(la) * Math.sin(angle) * Math.cos(b));
    const x = lo + Math.atan2(Math.sin(b) * Math.sin(angle) * Math.cos(la),
      Math.cos(angle) - Math.sin(la) * Math.sin(y));
    return [y / RAD, ((x / RAD + 540) % 360) - 180];
  });
}
