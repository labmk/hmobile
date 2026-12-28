/* hmtree — a family tree you host yourself.
 * Copyright (C) 2026 the hmtree contributors
 *
 * MIT licence, see LICENSE.hmtree.
 */
"use strict";
var __importDefault = (this && this.__importDefault) || function (mod) {
    return (mod && mod.__esModule) ? mod : { "default": mod };
};
Object.defineProperty(exports, "__esModule", { value: true });
exports.UNION_DROP = exports.LAYER_GAP = exports.SPOUSE_GAP = exports.CARD_H = exports.CARD_W = void 0;
exports.layerGap = layerGap;
exports.cardBox = cardBox;
exports.computeLayout = computeLayout;
const elk_bundled_js_1 = __importDefault(require("elkjs/lib/elk.bundled.js"));
const elk = new elk_bundled_js_1.default();
exports.CARD_W = 184;
exports.CARD_H = 64;
exports.SPOUSE_GAP = 8;
exports.LAYER_GAP = 170;
function layerGap(cardH) {
    return Math.max(96, Math.min(exports.LAYER_GAP, Math.round(cardH * 1.6)));
}
exports.UNION_DROP = 34;
function cardBox(scale = 1, hasPhoto = true) {
    return { w: Math.round((hasPhoto ? exports.CARD_W : exports.CARD_W - exports.CARD_H) * scale),
        h: Math.round(exports.CARD_H * scale) };
}
async function computeLayout(g, scale = 1) {
    const spouses = new Map();
    const add = (a, b) => {
        if (!spouses.has(a))
            spouses.set(a, new Set());
        spouses.get(a).add(b);
    };
    for (const u of g.unions) {
        if (u.a_id && u.b_id) {
            add(u.a_id, u.b_id);
            add(u.b_id, u.a_id);
        }
    }
    const unitOf = new Map();
    const units = [];
    const byAge = (a, b) => {
        const pa = g.people.find(p => p.id === a), pb = g.people.find(p => p.id === b);
        return (pa?.birth_y || 9999) - (pb?.birth_y || 9999) || a - b;
    };
    const claim = (members) => {
        const idx = units.length;
        units.push(members);
        for (const m of members)
            unitOf.set(m, idx);
    };
    const divorcedWith = (a, b) => g.unions.some(u => !!u.divorced &&
        ((u.a_id === a && u.b_id === b) || (u.a_id === b && u.b_id === a)));
    const ordered = [...g.people].sort((a, b) => (a.birth_y || 9999) - (b.birth_y || 9999) || a.id - b.id);
    for (const p of ordered) {
        const mine = [...(spouses.get(p.id) || [])];
        if (mine.length < 2 || unitOf.has(p.id))
            continue;
        const free = mine.filter(s => !unitOf.has(s)).sort(byAge);
        if (free.length < 2)
            continue;
        const left = free.filter(s => divorcedWith(p.id, s));
        const right = free.filter(s => !divorcedWith(p.id, s));
        if (!left.length) {
            const half = Math.floor(right.length / 2);
            claim([...right.slice(0, half), p.id, ...right.slice(half)]);
        }
        else {
            claim([...left, p.id, ...right]);
        }
    }
    for (const p of ordered) {
        if (unitOf.has(p.id))
            continue;
        const free = [...(spouses.get(p.id) || [])].filter(s => !unitOf.has(s));
        const left = free.filter(s => divorcedWith(p.id, s));
        const right = free.filter(s => !divorcedWith(p.id, s));
        claim([...left, p.id, ...right]);
    }
    const hasPhoto = new Set(g.people.filter((p) => p.photo).map((p) => p.id));
    const big = cardBox(scale, true);
    const small = cardBox(scale, false);
    const personW = (id) => (hasPhoto.has(id) ? big.w : small.w);
    const personH = (_id) => big.h;
    const bondMid = big.h / 2;
    const unitW = (u) => u.reduce((acc, id) => acc + personW(id), 0) + (u.length - 1) * exports.SPOUSE_GAP;
    const unitH = (_u) => big.h;
    const uniformH = big.h;
    const children = units.map((u, i) => ({
        id: `n${i}`, width: unitW(u), height: uniformH,
    }));
    const seen = new Set();
    const edges = [];
    for (const u of g.unions) {
        const parentUnit = u.a_id != null ? unitOf.get(u.a_id)
            : u.b_id != null ? unitOf.get(u.b_id) : undefined;
        if (parentUnit === undefined)
            continue;
        for (const c of u.children) {
            const cu = unitOf.get(c);
            if (cu === undefined || cu === parentUnit)
                continue;
            const key = `${parentUnit}->${cu}`;
            if (seen.has(key))
                continue;
            seen.add(key);
            edges.push({ id: `e${key}`, sources: [`n${parentUnit}`], targets: [`n${cu}`] });
        }
    }
    const res = await elk.layout({
        id: 'root',
        layoutOptions: {
            'elk.algorithm': 'layered',
            'elk.direction': 'DOWN',
            'elk.layered.spacing.nodeNodeBetweenLayers': String(layerGap(uniformH)),
            'elk.spacing.nodeNode': '44',
            'elk.layered.nodePlacement.strategy': 'BRANDES_KOEPF',
            'elk.layered.nodePlacement.bk.fixedAlignment': 'BALANCED',
            'elk.layered.considerModelOrder.strategy': 'NODES_AND_EDGES',
            'elk.layered.cycleBreaking.strategy': 'GREEDY',
            'elk.separateConnectedComponents': 'true',
            'elk.spacing.componentComponent': '70',
        },
        children,
        edges,
    });
    const unitPos = {};
    let width = 0, height = 0;
    for (const c of res.children || []) {
        const i = Number(c.id.slice(1));
        unitPos[i] = { x: c.x || 0, y: c.y || 0 };
        width = Math.max(width, (c.x || 0) + (c.width || 0));
        height = Math.max(height, (c.y || 0) + (c.height || 0));
    }
    const layers = new Map();
    units.forEach((_, i) => {
        const pos = unitPos[i];
        if (!pos)
            return;
        const key = Math.round(pos.y);
        if (!layers.has(key))
            layers.set(key, []);
        layers.get(key).push(i);
    });
    const layerYs = [...layers.keys()].sort((a, b) => a - b);
    let cursor = layerYs.length ? layerYs[0] : 0;
    height = 0;
    for (const key of layerYs) {
        const members = layers.get(key);
        const tall = Math.max(...members.map(i => unitH(units[i])));
        for (const i of members)
            unitPos[i].y = cursor;
        height = Math.max(height, cursor + tall);
        cursor += tall + layerGap(uniformH);
    }
    const people = {};
    const bonds = [];
    units.forEach((members, i) => {
        const base = unitPos[i];
        if (!base)
            return;
        let x = base.x;
        members.forEach(pid => {
            people[pid] = { x, y: base.y, w: personW(pid), h: personH(pid) };
            x += personW(pid) + exports.SPOUSE_GAP;
        });
        for (let k = 0; k + 1 < members.length; k++) {
            if (spouses.get(members[k])?.has(members[k + 1])) {
                bonds.push({ a: members[k], b: members[k + 1] });
            }
        }
    });
    const unions = {};
    for (const u of g.unions) {
        const a = u.a_id != null ? people[u.a_id] : undefined;
        const b = u.b_id != null ? people[u.b_id] : undefined;
        const anchor = a || b;
        if (!anchor)
            continue;
        const [L, R] = a && b ? (a.x <= b.x ? [a, b] : [b, a]) : [undefined, undefined];
        const adjacent = !!(L && R) && L.y === R.y
            && R.x - (L.x + L.w) <= exports.SPOUSE_GAP + 1;
        let cx;
        let drop;
        let top;
        if (adjacent) {
            cx = (L.x + L.w + R.x) / 2;
            drop = Math.max(a.h, b.h);
            top = anchor.y + bondMid;
        }
        else if (a && b) {
            const aHub = (spouses.get(u.a_id)?.size || 0) > 1;
            const pick = aHub ? b : a;
            cx = pick.x + pick.w / 2;
            drop = pick.h;
            top = pick.y + pick.h;
        }
        else {
            cx = anchor.x + anchor.w / 2;
            drop = anchor.h;
            top = anchor.y + anchor.h;
        }
        unions[u.id] = {
            x: cx - 5,
            y: anchor.y + drop + exports.UNION_DROP,
            stem: anchor.y + drop + exports.UNION_DROP - top,
        };
    }
    return { people, unions, bonds, width, height };
}
