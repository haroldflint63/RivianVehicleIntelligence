// Interactive 3D pickup. An original model built from simple shapes, so there is no asset to
// download or license. Flutter creates it with VehicleTwin.create() and feeds it plain data.
//
// It draws only when something changes, so an idle page uses no GPU time.
import * as THREE from 'three';

const COLORS = {
  good: 0x34d399, warning: 0xf59e0b, critical: 0xef4444, none: 0x7c8794, primary: 0x267a65,
};
const HOME = { yaw: -0.72, pitch: 0.36, distance: 8.6 };

/** Side profile in metres: x is forward, y is up. */
function profile(points) {
  const s = new THREE.Shape();
  points.forEach(([x, y], i) => (i ? s.lineTo(x, y) : s.moveTo(x, y)));
  s.closePath();
  return s;
}

function extrude(points, width, bevel, material) {
  const g = new THREE.ExtrudeGeometry(profile(points), {
    depth: width - 2 * bevel, bevelEnabled: true, bevelSize: bevel, bevelThickness: bevel,
    bevelSegments: 5, steps: 1,
  });
  g.translate(0, 0, -(width - 2 * bevel) / 2);
  return new THREE.Mesh(g, material);
}

/** Soft studio reflections without loading an image. */
function studio(renderer) {
  const scene = new THREE.Scene();
  scene.background = new THREE.Color(0x20262c);
  const panel = (w, h, x, y, z, strength) => {
    const m = new THREE.Mesh(
      new THREE.PlaneGeometry(w, h),
      new THREE.MeshBasicMaterial({ color: new THREE.Color(strength, strength, strength),
        side: THREE.DoubleSide }));
    m.position.set(x, y, z);
    m.lookAt(0, 0, 0);
    scene.add(m);
  };
  panel(9, 4, 0, 7, 0, 5);
  panel(8, 2, 0, 3, 8, 2.4);
  panel(8, 2, 0, 3, -8, 2.4);
  panel(3, 3, 9, 2, 0, 1.4);
  const pmrem = new THREE.PMREMGenerator(renderer);
  const texture = pmrem.fromScene(scene, 0.03).texture;
  pmrem.dispose();
  return texture;
}

function build() {
  const truck = new THREE.Group();
  const parts = {}; // id -> { group, meshes, away }
  const paint = new THREE.MeshPhysicalMaterial({
    color: 0x2f6f60, metalness: 0.55, roughness: 0.34, clearcoat: 1, clearcoatRoughness: 0.12,
    transparent: true, side: THREE.DoubleSide,
  });
  const glass = new THREE.MeshPhysicalMaterial({
    color: 0x0c1216, metalness: 0.2, roughness: 0.08, transparent: true, opacity: 0.92,
  });
  const trim = new THREE.MeshStandardMaterial({
    color: 0x171c20, roughness: 0.75, transparent: true,
  });
  const lamp = new THREE.MeshStandardMaterial({
    color: 0xffffff, emissive: 0xf4f7ff, emissiveIntensity: 1.6, transparent: true,
  });
  const tail = new THREE.MeshStandardMaterial({
    color: 0xaa1111, emissive: 0xdd2222, emissiveIntensity: 1.1, transparent: true,
  });
  const shell = new THREE.Group();
  const lowerBody = [
    [-2.68, 0.5], [-2.7, 1.12], [-0.72, 1.14], [1.18, 1.14], [2.45, 1.06], [2.68, 0.94],
    [2.7, 0.5], [2.18, 0.5], [2.08, 0.78], [1.72, 0.94], [1.34, 0.94], [0.98, 0.78], [0.88, 0.46],
    [-0.98, 0.46], [-1.08, 0.78], [-1.44, 0.94], [-1.82, 0.94], [-2.18, 0.78], [-2.28, 0.5],
  ];
  shell.add(extrude(lowerBody, 1.98, 0.07, paint));
  const cab = [[-0.86, 1.1], [-0.74, 1.78], [0.38, 1.82], [1.2, 1.1]];
  shell.add(extrude(cab, 1.72, 0.08, paint));
  // Side windows sit just proud of the cab; the windshield and rear glass follow its slope.
  const windows = [[-0.66, 1.2], [-0.6, 1.68], [0.32, 1.71], [0.88, 1.2]];
  shell.add(extrude(windows, 1.79, 0.02, glass));
  const pane = (w, h, x, y, tilt) => {
    const m = new THREE.Mesh(new THREE.PlaneGeometry(w, h), glass);
    m.position.set(x, y, 0);
    m.rotation.set(0, Math.PI / 2, 0);
    m.rotateX(tilt);
    shell.add(m);
  };
  pane(1.5, 0.86, 0.9, 1.5, -0.85);
  const bed = new THREE.Mesh(new THREE.BoxGeometry(1.66, 0.03, 1.6), trim);
  bed.position.set(-1.76, 1.17, 0);
  shell.add(bed);
  const box = (w, h, d, x, y, z, m) => {
    const b = new THREE.Mesh(new THREE.BoxGeometry(w, h, d), m);
    b.position.set(x, y, z);
    shell.add(b);
  };
  box(0.05, 0.045, 1.62, 2.75, 0.93, 0, lamp);
  box(0.05, 0.05, 1.7, -2.76, 1.0, 0, tail);
  box(0.09, 0.2, 1.72, 2.72, 0.62, 0, trim);
  box(0.09, 0.2, 1.72, -2.72, 0.62, 0, trim);
  for (const side of [1, -1]) box(1.7, 0.07, 0.08, -0.05, 0.42, side * 0.97, trim);
  truck.add(shell);

  const material = () => new THREE.MeshStandardMaterial({
    color: COLORS.none, metalness: 0.35, roughness: 0.45, emissive: 0x000000,
  });
  const part = (id, away) => {
    const group = new THREE.Group();
    const p = { id, group, away: new THREE.Vector3(...away), meshes: [], material: material() };
    p.add = (geometry, x, y, z, rot = [0, 0, 0], m = p.material) => {
      const mesh = new THREE.Mesh(geometry, m);
      mesh.position.set(x, y, z);
      mesh.rotation.set(...rot);
      mesh.userData.part = id;
      p.meshes.push(mesh);
      group.add(mesh);
      return mesh;
    };
    parts[id] = p;
    truck.add(group);
    return p;
  };

  const battery = part('battery', [0, -0.62, 0]);
  battery.add(new THREE.BoxGeometry(2.05, 0.09, 1.42), -0.05, 0.42, 0);
  for (let i = 0; i < 6; i++) {
    for (const z of [-0.35, 0.35]) {
      battery.add(new THREE.BoxGeometry(0.29, 0.13, 0.62), -0.9 + i * 0.34, 0.53, z);
    }
  }
  const motor = (id, x, away) => {
    const m = part(id, away);
    m.add(new THREE.CylinderGeometry(0.2, 0.2, 0.62, 28), x, 0.56, 0, [Math.PI / 2, 0, 0]);
    for (const z of [-0.22, 0, 0.22]) {
      m.add(new THREE.CylinderGeometry(0.225, 0.225, 0.05, 28), x, 0.56, z, [Math.PI / 2, 0, 0]);
    }
    for (const z of [-0.55, 0.55]) {
      m.add(new THREE.CylinderGeometry(0.035, 0.035, 0.5, 12), x, 0.5, z, [Math.PI / 2, 0, 0]);
    }
  };
  motor('front_motor', 1.53, [0.55, 0.55, 0]);
  motor('rear_motor', -1.63, [-0.55, 0.55, 0]);

  const cooling = part('cooling', [1.15, 0.25, 0]);
  cooling.add(new THREE.BoxGeometry(0.08, 0.42, 1.2), 2.36, 0.72, 0);
  for (let i = 0; i < 7; i++) {
    cooling.add(new THREE.BoxGeometry(0.1, 0.02, 1.16), 2.36, 0.56 + i * 0.054, 0);
  }
  for (const z of [-0.42, 0.42]) {
    cooling.add(new THREE.CylinderGeometry(0.028, 0.028, 0.72, 10), 1.98, 0.62, z,
      [0, 0, Math.PI / 2]);
  }

  const rubber = new THREE.MeshStandardMaterial({ color: 0x14181b, roughness: 0.92 });
  const wheels = {
    // Facing +x with y up, the truck's right side is +z.
    tire_fl: [1.53, -0.86], tire_fr: [1.53, 0.86], tire_rl: [-1.63, -0.86], tire_rr: [-1.63, 0.86],
  };
  const spin = [];
  const brakes = part('regen', [0, 0, 0]);
  const suspension = part('suspension', [0, 0.7, 0]);
  for (const [id, [x, z]] of Object.entries(wheels)) {
    const side = Math.sign(z);
    const p = part(id, [0, 0, side * 0.75]);
    const wheel = new THREE.Group();
    wheel.position.set(x, 0.42, z);
    const tire = new THREE.Mesh(new THREE.TorusGeometry(0.315, 0.115, 18, 40), rubber);
    tire.scale.z = 1.15;
    const ring = new THREE.Mesh(new THREE.TorusGeometry(0.235, 0.022, 10, 40), p.material);
    ring.position.z = side * 0.11;
    const rim = new THREE.Mesh(new THREE.CylinderGeometry(0.225, 0.225, 0.16, 28),
      new THREE.MeshStandardMaterial({ color: 0x59636c, metalness: 0.75, roughness: 0.35 }));
    rim.rotation.x = Math.PI / 2;
    wheel.add(tire, ring, rim);
    for (let i = 0; i < 5; i++) {
      const spoke = new THREE.Mesh(new THREE.BoxGeometry(0.05, 0.4, 0.03),
        new THREE.MeshStandardMaterial({ color: 0xaeb7bf, metalness: 0.7, roughness: 0.3 }));
      spoke.position.z = side * 0.085;
      spoke.rotation.z = (i * Math.PI) / 5;
      wheel.add(spoke);
    }
    wheel.traverse((m) => { if (m.isMesh) { m.userData.part = id; p.meshes.push(m); } });
    p.group.add(wheel);
    spin.push(wheel);
    brakes.add(new THREE.CylinderGeometry(0.17, 0.17, 0.03, 28), x, 0.42, z - side * 0.16,
      [Math.PI / 2, 0, 0]);
    suspension.add(new THREE.CylinderGeometry(0.045, 0.045, 0.42, 12), x, 0.78, side * 0.62,
      [side * -0.18, 0, 0]);
    suspension.add(new THREE.TorusGeometry(0.075, 0.014, 8, 20), x, 0.8, side * 0.62,
      [Math.PI / 2 - side * 0.18, 0, 0]);
    suspension.add(new THREE.TorusGeometry(0.075, 0.014, 8, 20), x, 0.72, side * 0.635,
      [Math.PI / 2 - side * 0.18, 0, 0]);
  }
  const port = part('charge_port', [0.1, 0.1, -0.65]);
  port.add(new THREE.CylinderGeometry(0.085, 0.085, 0.05, 24), 2.36, 0.82, -0.99,
    [Math.PI / 2, 0, 0]);

  // Energy flow: dots along the high-voltage path between the pack and each motor.
  const flow = [];
  const dot = new THREE.SphereGeometry(0.042, 10, 8);
  const flowMaterial = new THREE.MeshBasicMaterial({ color: 0xffb800, depthTest: false,
    transparent: true });
  for (const end of [1.53, -1.63]) {
    for (let i = 0; i < 5; i++) {
      const m = new THREE.Mesh(dot, flowMaterial);
      m.renderOrder = 5;
      truck.add(m);
      flow.push({ mesh: m, from: end > 0 ? 0.9 : -1.0, to: end, phase: i / 5 });
    }
  }
  return { truck, shell, shellMaterials: [paint, glass, trim, lamp, tail], paint, parts, spin,
    flow, flowMaterial };
}

/** Blue when cool, through amber, to red at the limit. */
function heatColor(share) {
  const c = new THREE.Color();
  const s = Math.min(1, Math.max(0, share));
  return c.setHSL(0.58 * (1 - s) ** 1.2, 0.85, 0.52);
}

function create(host, onSelect) {
  let renderer;
  try {
    renderer = new THREE.WebGLRenderer({ antialias: true, alpha: true,
      powerPreference: 'low-power' });
  } catch {
    return null; // the caller shows the 2D drawing instead
  }
  const canvas = renderer.domElement;
  Object.assign(canvas.style, { width: '100%', height: '100%', display: 'block',
    touchAction: 'pan-y', cursor: 'grab' });
  host.append(canvas);
  const scene = new THREE.Scene();
  scene.environment = studio(renderer);
  renderer.toneMapping = THREE.ACESFilmicToneMapping;
  const key = new THREE.DirectionalLight(0xffffff, 1.4);
  key.position.set(4, 7, 5);
  scene.add(key, new THREE.AmbientLight(0xffffff, 0.35));
  const model = build();
  scene.add(model.truck);
  const ground = new THREE.Mesh(new THREE.CircleGeometry(2.75, 64),
    new THREE.MeshBasicMaterial({ color: 0x000000, transparent: true, opacity: 0.16 }));
  ground.rotation.x = -Math.PI / 2;
  scene.add(ground);

  const camera = new THREE.PerspectiveCamera(32, 1, 0.1, 60);
  const view = { ...HOME, target: new THREE.Vector3(0, 0.55, 0) };
  const want = { ...HOME, target: view.target.clone() };
  let state = { status: {}, heat: {}, power: 0, speed: 0, xray: true, exploded: false,
    thermal: false, flow: true, selected: null, still: false };
  let spread = 0, opacity = 0.16, running = true, visible = true, dirty = true, last = 0, frame = 0;

  const paintParts = () => {
    for (const p of Object.values(model.parts)) {
      const status = state.status[p.id] ?? 'none';
      const heat = state.heat[p.id];
      const color = state.thermal
        ? (heat == null ? new THREE.Color(COLORS.none) : heatColor(heat))
        : new THREE.Color(COLORS[status]);
      p.material.color.copy(color);
      const chosen = state.selected === p.id;
      const loud = status === 'warning' || status === 'critical';
      p.material.emissive.copy(color);
      p.material.emissiveIntensity = chosen ? 0.75 : loud ? 0.6 : state.thermal ? 0.35 : 0.16;
    }
    model.flowMaterial.color.set(state.power < 0 ? 0x34d399 : 0xffb800);
  };

  const place = () => {
    const r = Math.cos(view.pitch) * view.distance;
    camera.position.set(view.target.x + r * Math.cos(view.yaw + Math.PI / 2),
      view.target.y + Math.sin(view.pitch) * view.distance,
      view.target.z + r * Math.sin(view.yaw + Math.PI / 2));
    camera.lookAt(view.target);
  };

  const step = (now) => {
    if (!running) return;
    frame = requestAnimationFrame(step);
    if (!visible || document.hidden || now - last < 30) return;
    const dt = Math.min(0.1, (now - last) / 1000);
    last = now;
    const ease = state.still ? 1 : 1 - Math.exp(-dt * 7);
    let moving = false;
    const toward = (a, b) => {
      if (Math.abs(b - a) < 0.0008) return b;
      moving = true;
      return a + (b - a) * ease;
    };
    view.yaw = toward(view.yaw, want.yaw);
    view.pitch = toward(view.pitch, want.pitch);
    view.distance = toward(view.distance, want.distance);
    for (const axis of ['x', 'y', 'z']) {
      view.target[axis] = toward(view.target[axis], want.target[axis]);
    }
    spread = toward(spread, state.exploded ? 1 : 0);
    opacity = toward(opacity, state.xray || state.exploded || state.thermal ? 0.16 : 1);
    const flowing = state.flow && Math.abs(state.power) > 1 && opacity < 0.9 && spread < 0.05;
    const rolling = state.speed > 0.5 && !state.still;
    if (!moving && !dirty && !(flowing && !state.still) && !rolling) return;
    dirty = false;

    for (const p of Object.values(model.parts)) p.group.position.copy(p.away)
      .multiplyScalar(spread);
    model.shell.position.y = spread * 1.15;
    for (const m of model.shellMaterials) {
      m.opacity = m === model.paint ? opacity : Math.min(opacity * 1.6, 0.95);
      m.depthWrite = opacity > 0.9;
    }
    if (rolling) for (const w of model.spin) w.rotation.z -= Math.min(state.speed, 45) * dt * 0.32;
    for (const f of model.flow) {
      f.mesh.visible = flowing;
      if (!flowing) continue;
      const pace = 0.25 + Math.min(1, Math.abs(state.power) / 120) * 0.9;
      if (!state.still) f.phase = (f.phase + dt * pace) % 1;
      const s = state.power < 0 ? 1 - f.phase : f.phase;
      f.mesh.position.set(f.from + (f.to - f.from) * s, 0.62, 0);
    }
    place();
    renderer.render(scene, camera);
  };

  const resize = () => {
    const { width, height } = host.getBoundingClientRect();
    if (!width || !height) return;
    renderer.setPixelRatio(Math.min(devicePixelRatio, width < 500 ? 1.5 : 2));
    renderer.setSize(width, height, false);
    camera.aspect = width / height;
    // Keep the whole truck in view when the panel is narrow.
    camera.fov = camera.aspect < 1.9 ? Math.min(52, 25 * (1.9 / camera.aspect)) : 25;
    camera.updateProjectionMatrix();
    dirty = true;
  };
  const watchSize = new ResizeObserver(resize);
  watchSize.observe(host);
  const watchView = new IntersectionObserver(([e]) => { visible = e.isIntersecting; dirty = true; });
  watchView.observe(host);

  const zoom = (factor) => {
    want.distance = Math.min(14, Math.max(3.2, want.distance * factor));
    dirty = true;
  };
  const pointers = new Map();
  let travelled = 0, gap = 0;
  canvas.addEventListener('pointerdown', (e) => {
    pointers.set(e.pointerId, [e.clientX, e.clientY]);
    travelled = gap = 0;
    canvas.setPointerCapture(e.pointerId);
    canvas.style.cursor = 'grabbing';
  });
  canvas.addEventListener('pointermove', (e) => {
    const from = pointers.get(e.pointerId);
    if (!from) return;
    const [dx, dy] = [e.clientX - from[0], e.clientY - from[1]];
    pointers.set(e.pointerId, [e.clientX, e.clientY]);
    travelled += Math.abs(dx) + Math.abs(dy);
    if (pointers.size === 2) {
      const [a, b] = [...pointers.values()];
      const now = Math.hypot(a[0] - b[0], a[1] - b[1]);
      if (gap) zoom(gap / now);
      gap = now;
    } else {
      want.yaw += dx * 0.009;
      want.pitch = Math.min(1.45, Math.max(0.02, want.pitch + dy * 0.007));
    }
    dirty = true;
  });
  const release = (e) => { pointers.delete(e.pointerId); gap = 0; canvas.style.cursor = 'grab'; };
  canvas.addEventListener('pointercancel', release);
  const ray = new THREE.Raycaster();
  canvas.addEventListener('pointerup', (e) => {
    release(e);
    if (travelled > 6) return;
    const b = canvas.getBoundingClientRect();
    ray.setFromCamera(new THREE.Vector2(((e.clientX - b.left) / b.width) * 2 - 1,
      1 - ((e.clientY - b.top) / b.height) * 2), camera);
    const meshes = Object.values(model.parts).flatMap((p) => p.meshes);
    const solid = opacity > 0.9 ? model.shell.children : [];
    const hit = ray.intersectObjects([...meshes, ...solid], false)[0];
    onSelect(hit?.object.userData.part ?? '');
  });
  // Plain scrolling belongs to the page. Zoom needs ctrl or a trackpad pinch.
  canvas.addEventListener('wheel', (e) => {
    if (!e.ctrlKey && !e.metaKey) return;
    e.preventDefault();
    zoom(1 + e.deltaY * 0.004);
  }, { passive: false });
  canvas.addEventListener('webglcontextrestored', () => { dirty = true; });

  paintParts();
  frame = requestAnimationFrame(step);
  return {
    update(json) {
      const next = JSON.parse(json);
      const focus = next.selected !== state.selected || next.exploded !== state.exploded;
      state = { ...state, ...next };
      if (focus) {
        const p = model.parts[state.selected];
        const box = p && new THREE.Box3().setFromObject(p.group);
        const small = p && !['battery', 'regen', 'suspension'].includes(state.selected);
        want.target = small ? box.getCenter(new THREE.Vector3()).lerp(
          new THREE.Vector3(0, 0.55, 0), 0.65) : new THREE.Vector3(0, 0.55, 0);
        // Pulled apart, the truck needs more room.
        want.distance = (small ? 6.2 : HOME.distance) * (state.exploded ? 1.32 : 1);
        if (state.selected?.startsWith('tire_')) {
          want.yaw = state.selected.endsWith('r') ? -0.5 : Math.PI + 0.5;
        }
      }
      paintParts();
      dirty = true;
    },
    zoom,
    reset() { Object.assign(want, HOME, { target: new THREE.Vector3(0, 0.55, 0) }); dirty = true; },
    destroy() {
      running = false;
      cancelAnimationFrame(frame);
      watchSize.disconnect();
      watchView.disconnect();
      scene.traverse((o) => { o.geometry?.dispose(); [o.material].flat().forEach((m) => m?.dispose()); });
      scene.environment.dispose();
      renderer.dispose();
      renderer.forceContextLoss();
      canvas.remove();
    },
  };
}

export { create };
