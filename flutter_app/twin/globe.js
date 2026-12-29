// The Earth with satellites and vehicles, in 3D or as a flat map. Flutter creates it, feeds it
// plain data and is told what is in view. Land outlines are Natural Earth, public domain.
//
// Satellites are one instanced mesh, so 450 of them cost a single draw call. Nothing is computed
// or drawn while the globe is off screen, and a paused globe draws only when something changes.
import * as THREE from 'three';
import { feature } from 'topojson-client';
import atlas from 'world-atlas/land-110m.json';
import { EARTH_KM, Observer, circle, ground, parse, position, reach, speed, sun, turn } from './orbits.js';

const land = feature(atlas, atlas.objects.land).features.flatMap((f) =>
  f.geometry.type === 'Polygon' ? [f.geometry.coordinates] : f.geometry.coordinates);
const DARK = { sea: '#141c24', land: '#33424f', grid: '#1d2832', satellite: 0x22d3ee, idle: 0x51626f,
  climbing: 0x6b5a3a, vehicle: 0x34d399, chosen: 0xffb800, text: '#f8fafc', night: 'rgba(0,0,0,.42)' };
const LIGHT = { sea: '#dfe8ee', land: '#b3c1cb', grid: '#cfdae1', satellite: 0x0e7490, idle: 0x7c8d99,
  climbing: 0xb59a66, vehicle: 0x0b7a4b, chosen: 0xb36b00, text: '#101418', night: 'rgba(16,28,38,.22)' };
const css = (hex) => `#${hex.toString(16).padStart(6, '0')}`;
const HOME = { yaw: null, pitch: 0.55, distance: 2.75 };

/** Earth-fixed kilometres to scene units, where the Earth has radius 1 and north is up. */
const place = ([x, y, z], to = new THREE.Vector3()) => to.set(x / EARTH_KM, z / EARTH_KM, -y / EARTH_KM);
const onGround = (lat, lon, lift = 1.002) => {
  const la = lat * Math.PI / 180, lo = lon * Math.PI / 180;
  return new THREE.Vector3(Math.cos(la) * Math.cos(lo), Math.sin(la), -Math.cos(la) * Math.sin(lo))
    .multiplyScalar(lift);
};

function drawMap(g, w, h, colors) {
  g.fillStyle = colors.sea;
  g.fillRect(0, 0, w, h);
  g.strokeStyle = colors.grid;
  g.lineWidth = Math.max(1, w / 2048);
  g.beginPath();
  for (let lon = 0; lon <= 360; lon += 30) { g.moveTo(lon / 360 * w, 0); g.lineTo(lon / 360 * w, h); }
  for (let lat = 0; lat <= 180; lat += 30) { g.moveTo(0, lat / 180 * h); g.lineTo(w, lat / 180 * h); }
  g.stroke();
  g.fillStyle = colors.land;
  g.beginPath();
  for (const polygon of land) {
    for (const ring of polygon) {
      ring.forEach(([lon, lat], i) => {
        const x = (lon + 180) / 360 * w, y = (90 - lat) / 180 * h;
        if (i) g.lineTo(x, y); else g.moveTo(x, y);
      });
      g.closePath();
    }
  }
  g.fill('evenodd');
}

/** Everything that depends only on the data and the time, shared by both views. */
class Sky {
  constructor() {
    this.sats = [];
    this.places = [];
    this.view = [];
    this.vehicles = [];
  }

  compute(ms, minElevation, filter) {
    const angle = turn(ms);
    const wanted = filter.trim().toLowerCase();
    this.sats.forEach((s, i) => {
      this.places[i] = position(s, ms, angle);
      s.shown = !!this.places[i] && (!wanted || s.name.toLowerCase().includes(wanted));
      s.up = false;
    });
    this.view = this.vehicles.map((v) => {
      const found = [];
      this.sats.forEach((s, i) => {
        if (!s.operating || !this.places[i]) return;
        const look = v.observer.look(this.places[i]);
        if (look.elevation >= minElevation) {
          s.up = true;
          found.push({ i, ...look });
        }
      });
      return found.sort((a, b) => b.elevation - a.elevation);
    });
  }
}

/** The satellites a vehicle gets a line to: the one in use during a mission, else those in view. */
const linked = (sky, state, found, v) => state.serving === undefined
  ? (v ? found.slice(0, 1) : found)
  : found.filter((f) => sky.sats[f.i].name === state.serving);

/** setFromPoints never makes a buffer larger, so a line that grows needs a new one. */
function setPoints(line, points) {
  if ((line.geometry.attributes.position?.count ?? 0) < points.length) {
    line.geometry.dispose();
    line.geometry = new THREE.BufferGeometry();
  }
  line.geometry.setFromPoints(points);
  line.geometry.setDrawRange(0, points.length);
}

class Globe {
  constructor(host) {
    this.renderer = new THREE.WebGLRenderer({ antialias: true, alpha: true, powerPreference: 'low-power' });
    this.canvas = this.renderer.domElement;
    host.append(this.canvas);
    this.scene = new THREE.Scene();
    this.camera = new THREE.PerspectiveCamera(38, 1, 0.05, 30);
    this.look = { ...HOME, yaw: 0 };
    this.want = { ...this.look };
    this.map = document.createElement('canvas');
    this.map.width = 2048;
    this.map.height = 1024;
    this.texture = new THREE.CanvasTexture(this.map);
    this.texture.colorSpace = THREE.SRGBColorSpace;
    this.texture.anisotropy = 4;
    this.earth = new THREE.Mesh(new THREE.SphereGeometry(1, 72, 48),
      new THREE.MeshLambertMaterial({ map: this.texture }));
    this.rim = new THREE.Mesh(new THREE.SphereGeometry(1.025, 48, 32),
      new THREE.MeshBasicMaterial({ transparent: true, opacity: 0.09, side: THREE.BackSide }));
    this.sun = new THREE.DirectionalLight(0xffffff, 2.9);
    this.scene.add(this.earth, this.rim, this.sun, new THREE.AmbientLight(0xffffff, 1.7));
    this.dots = null;
    this.lines = new THREE.LineSegments(new THREE.BufferGeometry(),
      new THREE.LineBasicMaterial({ transparent: true, opacity: 0.85 }));
    this.rings = new THREE.LineSegments(new THREE.BufferGeometry(),
      new THREE.LineBasicMaterial({ transparent: true, opacity: 0.35 }));
    this.area = new THREE.Line(new THREE.BufferGeometry(),
      new THREE.LineBasicMaterial({ transparent: true, opacity: 0.9 }));
    this.cover = new THREE.Line(new THREE.BufferGeometry(),
      new THREE.LineBasicMaterial({ transparent: true, opacity: 0.9 }));
    for (const l of [this.lines, this.rings, this.area, this.cover]) l.frustumCulled = false;
    this.cars = new THREE.Group();
    this.scene.add(this.lines, this.rings, this.area, this.cover, this.cars);
    this.spot = new THREE.Object3D();
    this.tint = new THREE.Color();
  }

  style(colors) {
    this.colors = colors;
    drawMap(this.map.getContext('2d'), 2048, 1024, colors);
    this.texture.needsUpdate = true;
    this.rim.material.color.set(colors.satellite);
    this.lines.material.color.set(colors.satellite);
    this.rings.material.color.set(colors.satellite);
    this.area.material.color.set(colors.vehicle);
    this.cover.material.color.set(colors.chosen);
  }

  load(sky) {
    if (this.dots) { this.scene.remove(this.dots); this.dots.dispose(); this.dots.geometry.dispose(); }
    this.dots = new THREE.InstancedMesh(new THREE.OctahedronGeometry(0.0085),
      new THREE.MeshBasicMaterial(), Math.max(1, sky.sats.length));
    this.dots.frustumCulled = false;
    this.scene.add(this.dots);
  }

  setVehicles(vehicles) {
    this.cars.clear();
    vehicles.forEach((v, i) => {
      const m = new THREE.Mesh(new THREE.SphereGeometry(i ? 0.009 : 0.014, 16, 12),
        new THREE.MeshBasicMaterial({ color: this.colors.vehicle }));
      m.position.copy(onGround(v.lat, v.lon, 1.006));
      this.cars.add(m);
    });
  }

  aim(vehicle, still, near) {
    this.want.yaw = vehicle.lon * Math.PI / 180 + 0.25;
    this.want.pitch = Math.max(0.1, Math.min(1.2, vehicle.lat * Math.PI / 180 - 0.12));
    this.want.distance = near ? 1.95 : HOME.distance;
    if (still) Object.assign(this.look, this.want);
  }

  drag(dx, dy) {
    const k = 0.0045 * (this.want.distance - 1) / 1.75;
    this.want.yaw -= dx * k;
    this.want.pitch = Math.max(-1.45, Math.min(1.45, this.want.pitch + dy * k));
  }

  zoom(f) { this.want.distance = Math.max(1.35, Math.min(6, this.want.distance * f)); }

  settle(dt) {
    const k = 1 - Math.exp(-dt * 9);
    let moving = false;
    for (const key of ['yaw', 'pitch', 'distance']) {
      const gap = this.want[key] - this.look[key];
      this.look[key] += gap * k;
      if (Math.abs(gap) > 0.0004) moving = true;
    }
    return moving;
  }

  draw(sky, state, ms) {
    const s = sun(ms);
    this.sun.position.copy(onGround(s.lat, s.lon, 10));
    const { yaw, pitch, distance } = this.look;
    this.camera.position.set(Math.cos(pitch) * Math.cos(yaw), Math.sin(pitch),
      -Math.cos(pitch) * Math.sin(yaw)).multiplyScalar(distance);
    this.camera.lookAt(0, 0, 0);
    const close = Math.max(0.55, Math.min(1.3, (distance - 1) / 1.75));
    sky.sats.forEach((sat, i) => {
      const hidden = !sat.shown || (state.visibleOnly && !sat.up);
      const chosen = sat.id === state.selected;
      if (sky.places[i]) place(sky.places[i], this.spot.position);
      this.spot.scale.setScalar(hidden ? 0 : close * (chosen ? 2.6 : sat.up ? 1.9 : 1));
      this.spot.updateMatrix();
      this.dots.setMatrixAt(i, this.spot.matrix);
      this.dots.setColorAt(i, this.tint.set(chosen ? this.colors.chosen : sat.up
        ? this.colors.satellite : sat.operating ? this.colors.idle : this.colors.climbing));
    });
    this.dots.count = sky.sats.length;
    this.dots.instanceMatrix.needsUpdate = true;
    if (this.dots.instanceColor) this.dots.instanceColor.needsUpdate = true;

    const links = [];
    sky.view.forEach((found, v) => {
      const from = onGround(sky.vehicles[v].lat, sky.vehicles[v].lon, 1.006);
      // The main vehicle shows every satellite it can see; the others only their best.
      for (const f of linked(sky, state, found, v)) links.push(from, place(sky.places[f.i]));
    });
    setPoints(this.lines, links);
    this.lines.visible = links.length > 0;

    const rings = [];
    if (state.orbits) {
      const angle = turn(ms);
      const some = sky.sats.filter((x) => x.id === state.selected || (sky.view[0] ?? []).some((f) => sky.sats[f.i] === x));
      for (const sat of some) {
        const period = 5700000;
        let last = null;
        for (let k = 0; k <= 72; k++) {
          const at = position(sat, ms + (k / 72) * period, angle);
          const p = at && place(at);
          if (p && last) rings.push(last, p);
          last = p;
        }
      }
    }
    setPoints(this.rings, rings);
    this.rings.visible = rings.length > 0;

    const ring = (line, lat, lon, altitude) => setPoints(line,
      circle(lat, lon, reach(altitude, state.minElevation)).map((c) => onGround(c[0], c[1], 1.004)));
    this.area.visible = sky.vehicles.length > 0;
    if (this.area.visible) ring(this.area, sky.vehicles[0].lat, sky.vehicles[0].lon, 630);
    const at = sky.places[sky.sats.findIndex((x) => x.id === state.selected)];
    this.cover.visible = !!at;
    if (at) { const g = ground(at); ring(this.cover, g.lat, g.lon, g.altitude); }
    this.renderer.render(this.scene, this.camera);
  }

  resize(w, h) {
    this.renderer.setPixelRatio(Math.min(devicePixelRatio, w < 500 ? 1.5 : 2));
    this.renderer.setSize(w, h, false);
    this.camera.aspect = w / h;
    this.camera.fov = w / h < 1 ? 38 / (w / h) ** 0.75 : 38;
    this.camera.updateProjectionMatrix();
    this.size = [w, h];
  }

  /** Index of the satellite nearest a click, ignoring those behind the Earth. */
  hit(sky, x, y) {
    let best = -1, near = 18;
    const v = new THREE.Vector3(), eye = this.camera.position;
    sky.sats.forEach((s, i) => {
      if (!s.shown || !sky.places[i]) return;
      place(sky.places[i], v);
      const toward = v.clone().sub(eye), length = toward.length();
      const along = -eye.dot(toward) / length;
      const miss = Math.sqrt(Math.max(0, eye.lengthSq() - along * along));
      if (along > 0 && along < length && miss < 1) return;
      v.project(this.camera);
      const d = Math.hypot((v.x + 1) / 2 * this.size[0] - x, (1 - v.y) / 2 * this.size[1] - y);
      if (d < near) { near = d; best = i; }
    });
    return best;
  }

  destroy() {
    this.scene.traverse((o) => { o.geometry?.dispose(); o.material?.dispose?.(); });
    this.texture.dispose();
    this.renderer.dispose();
    this.renderer.forceContextLoss();
    this.canvas.remove();
  }
}

/** The light version: a flat map on a plain canvas, for phones and browsers without WebGL. */
class FlatMap {
  constructor(host) {
    this.canvas = document.createElement('canvas');
    host.append(this.canvas);
    this.g = this.canvas.getContext('2d');
    this.back = document.createElement('canvas');
    this.scale = 1;
    this.middle = [-100, 38];
  }

  style(colors) { this.colors = colors; if (this.size) this.resize(...this.size); }
  load() {}
  setVehicles() {}
  aim(v) { this.middle = [v.lon, v.lat]; this.scale = 2.4; this.clamp(); }
  zoom(f) { this.scale = Math.max(1, Math.min(8, this.scale / f)); this.clamp(); }
  settle() { return false; }

  resize(w, h) {
    this.size = [w, h];
    const ratio = Math.min(devicePixelRatio, 2);
    this.canvas.width = w * ratio;
    this.canvas.height = h * ratio;
    this.ratio = ratio;
    this.back.width = 2048;
    this.back.height = 1024;
    drawMap(this.back.getContext('2d'), 2048, 1024, this.colors);
    this.clamp();
  }

  clamp() {
    if (!this.size) return;
    const [w, h] = this.size;
    // The whole world fits across at scale 1, and never shows an edge above or below.
    this.unit = Math.max(w / 360, h / 180) * this.scale;
    const lat = Math.max(0, 90 - h / 2 / this.unit), lon = Math.max(0, 180 - w / 2 / this.unit);
    this.middle = [Math.max(-lon, Math.min(lon, this.middle[0])),
      Math.max(-lat, Math.min(lat, this.middle[1]))];
  }

  drag(dx, dy) {
    this.middle[0] -= dx / this.unit;
    this.middle[1] += dy / this.unit;
    this.clamp();
  }

  at(lat, lon) {
    return [this.size[0] / 2 + (lon - this.middle[0]) * this.unit,
      this.size[1] / 2 - (lat - this.middle[1]) * this.unit];
  }

  path(points) {
    let last = null;
    this.g.beginPath();
    for (const [lat, lon] of points) {
      const p = this.at(lat, lon);
      if (last === null || Math.abs(lon - last) > 180) this.g.moveTo(...p); else this.g.lineTo(...p);
      last = lon;
    }
    this.g.stroke();
  }

  draw(sky, state, ms) {
    const { g, colors, size: [w, h] } = this;
    g.setTransform(this.ratio, 0, 0, this.ratio, 0, 0);
    g.clearRect(0, 0, w, h);
    const [left, top] = this.at(90, -180);
    g.drawImage(this.back, left, top, 360 * this.unit, 180 * this.unit);

    const s = sun(ms);
    g.fillStyle = colors.night;
    g.beginPath();
    const tilt = Math.tan((Math.abs(s.lat) < 0.1 ? 0.1 : s.lat) * Math.PI / 180);
    for (let lon = -180; lon <= 180; lon += 3) {
      const edge = Math.atan(-Math.cos((lon - s.lon) * Math.PI / 180) / tilt) * 180 / Math.PI;
      const p = this.at(edge, lon);
      if (lon === -180) g.moveTo(...p); else g.lineTo(...p);
    }
    const dark = s.lat > 0 ? -90 : 90;
    g.lineTo(...this.at(dark, 180));
    g.lineTo(...this.at(dark, -180));
    g.fill();

    const spots = sky.places.map((p) => p && ground(p));
    g.lineWidth = 1.5;
    if (sky.vehicles[0]) {
      const v = sky.vehicles[0];
      g.strokeStyle = css(colors.vehicle);
      this.path(circle(v.lat, v.lon, reach(630, state.minElevation)));
    }
    const chosen = sky.sats.findIndex((x) => x.id === state.selected);
    if (spots[chosen]) {
      const c = spots[chosen];
      g.strokeStyle = css(colors.chosen);
      this.path(circle(c.lat, c.lon, reach(c.altitude, state.minElevation)));
      if (state.orbits) {
        g.globalAlpha = 0.6;
        this.path(Array.from({ length: 97 }, (_, k) => {
          const c2 = ground(position(sky.sats[chosen], ms + (k - 48) * 60000));
          return [c2.lat, c2.lon];
        }));
        g.globalAlpha = 1;
      }
    }
    g.strokeStyle = css(colors.satellite);
    sky.view.forEach((found, v) => {
      for (const f of linked(sky, state, found, v)) {
        const c = spots[f.i];
        this.path([[sky.vehicles[v].lat, sky.vehicles[v].lon], [c.lat, c.lon]]);
      }
    });
    sky.sats.forEach((sat, i) => {
      if (!sat.shown || (state.visibleOnly && !sat.up)) return;
      const [x, y] = this.at(spots[i].lat, spots[i].lon);
      if (x < -5 || y < -5 || x > w + 5 || y > h + 5) return;
      g.fillStyle = css(i === chosen ? colors.chosen : sat.up ? colors.satellite
        : sat.operating ? colors.idle : colors.climbing);
      g.beginPath();
      g.arc(x, y, i === chosen ? 6 : sat.up ? 5 : 2.4, 0, 7);
      g.fill();
    });
    sky.vehicles.forEach((v, i) => {
      const [x, y] = this.at(v.lat, v.lon);
      g.fillStyle = css(colors.vehicle);
      g.beginPath();
      g.arc(x, y, i ? 3.5 : 6, 0, 7);
      g.fill();
    });
  }

  hit(sky, x, y) {
    let best = -1, near = 20;
    sky.sats.forEach((s, i) => {
      if (!s.shown || !sky.places[i]) return;
      const c = ground(sky.places[i]);
      const p = this.at(c.lat, c.lon);
      const d = Math.hypot(p[0] - x, p[1] - y);
      if (d < near) { near = d; best = i; }
    });
    return best;
  }

  destroy() { this.canvas.remove(); }
}

/**
 * onReport receives JSON about four times a second: the time, what the main vehicle can see, and
 * the selected satellite.
 */
export function create(host, options, onSelect, onReport) {
  let state = { flat: false, dark: true, playing: true, speed: 1, minElevation: 25, selected: 0,
    orbits: true, visibleOnly: false, filter: '', still: false, ...JSON.parse(options) };
  const sky = new Sky();
  let view, frame = 0, visible = true, dirty = true, running = true, last = 0, reported = 0;
  let clock = Date.now();

  const open = () => {
    try {
      view = state.flat ? new FlatMap(host) : new Globe(host);
    } catch {
      view = new FlatMap(host); // no WebGL
      state.flat = true;
    }
    Object.assign(view.canvas.style, { width: '100%', height: '100%', display: 'block',
      touchAction: 'pan-y', cursor: 'grab' });
    view.canvas.setAttribute('role', 'img');
    view.canvas.setAttribute('aria-label',
      'Map of satellites and vehicles. The same information is in the lists on this page.');
    view.style(state.dark ? DARK : LIGHT);
    listen(view.canvas);
    resize();
    view.load(sky);
    view.setVehicles(sky.vehicles);
    if (sky.vehicles[0]) view.aim(sky.vehicles[0], true, state.near);
  };

  const resize = () => {
    const { width, height } = host.getBoundingClientRect();
    if (width && height && view) { view.resize(width, height); dirty = true; }
  };

  const report = () => {
    const about = (i, look) => {
      const s = sky.sats[i];
      const g = ground(sky.places[i]);
      return { name: s.name, id: s.id, lat: g.lat, lon: g.lon, altitude: g.altitude,
        speed: speed(s, clock), operating: s.operating, epoch: s.epoch, ...look };
    };
    const chosen = sky.sats.findIndex((s) => s.id === state.selected);
    const eye = sky.vehicles[0]?.observer;
    onReport(JSON.stringify({
      time: clock, flat: state.flat,
      view: (sky.view[0] ?? []).slice(0, 12).map((f) => about(f.i, f)),
      counts: sky.view.map((v) => v.length),
      selected: chosen >= 0 && sky.places[chosen]
        ? about(chosen, eye?.look(sky.places[chosen])) : null,
    }));
  };

  const step = (now) => {
    if (!running) return;
    frame = requestAnimationFrame(step);
    const dt = Math.min(0.1, (now - last) / 1000 || 0);
    last = now;
    if (!visible || document.hidden || !view.size) return;
    if (state.playing) clock += dt * 1000 * state.speed;
    const moving = view.settle(state.still ? 1 : dt);
    // At normal speed satellites move less than a pixel per frame, so ten frames a second is
    // plenty. Dragging and fast playback get every frame.
    const due = state.playing && (state.speed >= 30 || now - (view.drawn ?? 0) > 100);
    if (!dirty && !moving && !due) return;
    if (dirty || due) sky.compute(clock, state.minElevation, state.filter);
    dirty = false;
    view.drawn = now;
    view.draw(sky, state, clock);
    if (now - reported > 240) { reported = now; report(); }
  };

  const listen = (canvas) => {
    const pointers = new Map();
    let travelled = 0, gap = 0;
    canvas.addEventListener('pointerdown', (e) => {
      pointers.set(e.pointerId, [e.clientX, e.clientY]);
      travelled = gap = 0;
      canvas.setPointerCapture(e.pointerId);
    });
    canvas.addEventListener('pointermove', (e) => {
      const from = pointers.get(e.pointerId);
      if (!from) return;
      const [dx, dy] = [e.clientX - from[0], e.clientY - from[1]];
      pointers.set(e.pointerId, [e.clientX, e.clientY]);
      travelled += Math.abs(dx) + Math.abs(dy);
      if (pointers.size === 2) {
        const [a, b] = [...pointers.values()];
        const size = Math.hypot(a[0] - b[0], a[1] - b[1]);
        if (gap) view.zoom(gap / size);
        gap = size;
      } else view.drag(dx, dy);
      dirty = true;
    });
    const release = (e) => { pointers.delete(e.pointerId); gap = 0; };
    canvas.addEventListener('pointercancel', release);
    canvas.addEventListener('pointerup', (e) => {
      release(e);
      if (travelled > 6) return;
      const b = canvas.getBoundingClientRect();
      const i = view.hit(sky, e.clientX - b.left, e.clientY - b.top);
      onSelect(i < 0 ? 0 : sky.sats[i].id);
    });
    canvas.addEventListener('wheel', (e) => {
      if (!e.ctrlKey && !e.metaKey) return; // plain scrolling belongs to the page
      e.preventDefault();
      view.zoom(1 + e.deltaY * 0.004);
      dirty = true;
    }, { passive: false });
    canvas.addEventListener('webglcontextrestored', () => { dirty = true; });
  };

  const sizes = new ResizeObserver(resize);
  sizes.observe(host);
  const seen = new IntersectionObserver(([e]) => { visible = e.isIntersecting; dirty = true; });
  seen.observe(host);
  open();
  frame = requestAnimationFrame(step);

  return {
    load(csv) { sky.sats = parse(csv); sky.places = []; view.load(sky); dirty = true; reported = 0; },
    update(json) {
      const next = JSON.parse(json);
      const before = state;
      state = { ...state, ...next };
      if (next.time !== undefined) clock = next.time;
      if (next.vehicles) {
        const moved = sky.vehicles[0]?.lat !== next.vehicles[0]?.lat;
        const far = !sky.vehicles[0] || (next.vehicles[0]
          && Math.abs(sky.vehicles[0].lat - next.vehicles[0].lat) > 1);
        sky.vehicles = next.vehicles.map((v) => ({ ...v, observer: new Observer(v.lat, v.lon) }));
        view.setVehicles(sky.vehicles);
        if (moved && far && sky.vehicles[0]) view.aim(sky.vehicles[0], state.still, state.near);
      }
      if (before.flat !== state.flat) { view.destroy(); open(); }
      else if (before.dark !== state.dark) {
        view.style(state.dark ? DARK : LIGHT);
        view.setVehicles(sky.vehicles);
      }
      dirty = true;
      reported = 0;
    },
    zoom(f) { view.zoom(f); dirty = true; },
    reset() { if (sky.vehicles[0]) view.aim(sky.vehicles[0], state.still, state.near); dirty = true; },
    destroy() {
      running = false;
      cancelAnimationFrame(frame);
      sizes.disconnect();
      seen.disconnect();
      view.destroy();
    },
  };
}
