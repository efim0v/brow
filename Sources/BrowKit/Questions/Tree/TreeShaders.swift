// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

/// The canvas's drawing program. It is compiled when the canvas is first made ready, from here: a
/// package built by `swift build` alone carries no compiled one. The structs repeat those of
/// `TreeRenderer.swift` field by field.
enum TreeShaders {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct Frame {
        float2 viewport;      // points
        float2 offset;
        float zoom, backing;
        float moves, tells;   // how far the nodes' way and a change of their content have come
        float glyphScale;
        int isExact;          // letters are drawn for this very zoom: one texel to a pixel
        int selected, hovered, wasSelected, wasHovered;
        float selecting, hovering;
        float2 mapOrigin, mapScale;
        float4 map;           // x, y, width, height
        float4 window;
        float mapShows;
    };
    struct Node { float2 from, to, size; float alphaFrom, alphaTo, litFrom, litTo, openFrom, openTo; };
    struct Mark { float2 origin, size; float a, b; uint node, kind; uint fill, stroke; float radius, border; uint glyph, pad; };
    struct Glyph { float2 uv, size, bearing; float isColored, pad; };

    static float2 origin(constant Node& n, constant Frame& f) { return mix(n.from, n.to, f.moves); }
    static float alpha(constant Node& n, constant Frame& f) { return saturate(mix(n.alphaFrom, n.alphaTo, f.moves)); }
    static float lit(constant Node& n, constant Frame& f) { return saturate(mix(n.litFrom, n.litTo, f.moves)); }
    static float4 rgba(uint c) { return float4(c & 255, (c >> 8) & 255, (c >> 16) & 255, (c >> 24) & 255) / 255; }
    static float4 clip(float2 px, constant Frame& f) {
        float2 p = px / (f.viewport * f.backing) * 2 - 1;
        return float4(p.x, -p.y, 0, 1);
    }
    static constant float4 nowhere = float4(2, 2, 0, 1);
    static float2 corner(uint v) { return float2(v & 1, v >> 1); }
    // Letters give way to plain strokes where they could not be read.
    static float readable(constant Frame& f) { return smoothstep(0.17, 0.27, f.zoom); }

    // MARK: the ground: a dot every 22 points

    struct Ground { float4 position [[position]]; };
    vertex Ground groundVertex(uint v [[vertex_id]]) {
        return { float4(float2((v << 1) & 2, v & 2) * 2 - 1, 0, 1) };
    }
    fragment float4 groundFragment(Ground in [[stage_in]], constant Frame& f [[buffer(0)]]) {
        float step = 22 * f.zoom * f.backing;
        float2 p = in.position.xy - f.offset * f.backing;
        float2 d = (fract(p / step) - 0.5) * step;
        float dot = 1 - smoothstep(0, 1, length(d) - f.backing * mix(0.55, 1.0, saturate(f.zoom)));
        return float4(float3(0.125 * dot * smoothstep(0.35, 0.6, f.zoom)), 1);
    }

    // MARK: wires, from a parent's right edge to a child's left one

    struct Wire { float4 position [[position]]; float across, extent; float3 color; float alpha; };
    constant int steps = 28;
    vertex Wire wireVertex(uint v [[vertex_id]], uint i [[instance_id]], constant Frame& f [[buffer(0)]],
                           constant Node* nodes [[buffer(1)]], constant uint2* wires [[buffer(2)]]) {
        Wire out;
        constant Node& child = nodes[wires[i].x];
        constant Node& parent = nodes[wires[i].y];
        float shows = alpha(child, f) * alpha(parent, f);
        float scale = f.zoom * f.backing;
        float2 shift = f.offset * f.backing;
        float2 a = (origin(parent, f) + float2(parent.size.x, parent.size.y / 2)) * scale + shift;
        float2 b = (origin(child, f) + float2(0, child.size.y / 2)) * scale + shift;
        float2 room = f.viewport * f.backing;
        if (shows <= 0.002 || max(a.y, b.y) < -4 || min(a.y, b.y) > room.y + 4 || max(a.x, b.x) < -4 || min(a.x, b.x) > room.x + 4) {
            out.position = nowhere;
            return out;
        }
        float t = float(v >> 1) / steps;
        float2 c1 = float2((a.x + b.x) / 2, a.y), c2 = float2((a.x + b.x) / 2, b.y);
        float s = 1 - t;
        float2 p = s * s * s * a + 3 * s * s * t * c1 + 3 * s * t * t * c2 + t * t * t * b;
        float2 d = 3 * s * s * (c1 - a) + 6 * s * t * (c2 - c1) + 3 * t * t * (b - c2);
        float2 along = length(d) > 0.001 ? normalize(d) : float2(1, 0);
        float width = max(1.5 * scale, 0.9);
        float side = (v & 1) ? 1 : -1;
        out.extent = width / 2;
        out.across = side * (out.extent + 1);
        out.position = clip(p + float2(-along.y, along.x) * out.across, f);
        out.color = mix(float3(0.085), float3(0.23, 0.23, 0.24), min(lit(child, f), lit(parent, f)));
        out.alpha = shows;
        return out;
    }
    fragment float4 wireFragment(Wire in [[stage_in]]) {
        float cover = saturate(in.extent + 0.5 - abs(in.across)) * in.alpha;
        return float4(in.color * cover, cover);
    }

    // MARK: what nodes are made of

    enum { body = 0, plate = 1, bar = 2, caret = 3, letter = 4, standIn = 5 };

    struct Ink {
        float4 position [[position]];
        float2 at;                     // from the middle, in pixels
        float2 extent [[flat]];
        float radius [[flat]], border [[flat]], ring [[flat]], part [[flat]], plate [[flat]];
        float4 fill [[flat]], stroke [[flat]];
        float2 uv;
        uint kind [[flat]];
        float isColored [[flat]];
    };

    vertex Ink markVertex(uint v [[vertex_id]], uint i [[instance_id]], constant Frame& f [[buffer(0)]],
                          constant Node* nodes [[buffer(1)]], constant Mark* marks [[buffer(2)]], constant Glyph* glyphs [[buffer(3)]]) {
        Ink out;
        out.position = nowhere;
        constant Mark& m = marks[i];
        constant Node& n = nodes[m.node];
        float shows = alpha(n, f) * mix(0.2, 1.0, lit(n, f));
        if (shows <= 0.002) { return out; }
        float scale = f.zoom * f.backing;
        float2 place = origin(n, f) * scale + f.offset * f.backing;
        if (f.isExact) { place = round(place); }
        float2 room = f.viewport * f.backing;
        if (place.y + n.size.y * scale < -8 || place.y > room.y + 8 || place.x + n.size.x * scale < -8 || place.x > room.x + 8) { return out; }

        uint kind = m.kind & 255, change = m.kind >> 8;
        float read = readable(f);
        if (kind == letter) { shows *= read; }
        if (kind == standIn) { shows *= 1 - read; }
        // What a node says now slides in from below, what it said goes up.
        float2 slide = 0;
        if (change == 1) { shows *= saturate(f.tells); slide.y = 7 * (1 - f.tells); }
        if (change == 2) { shows *= 1 - saturate(f.tells); slide.y = -7 * f.tells; }
        if (shows <= 0.002) { return out; }

        out.kind = kind;
        out.fill = rgba(m.fill);
        out.stroke = rgba(m.stroke);
        out.isColored = 0;
        out.ring = 0;
        out.part = 1;
        out.plate = 0;
        if (kind == letter) {
            float2 pen = place + (m.origin + slide) * scale;
            constant Glyph* g = glyphs + m.glyph * 4;
            float ratio = 1;
            if (f.isExact) {
                pen.y = round(pen.y);
                float quarter = floor(pen.x * 4 + 0.5);
                int part = int(quarter) & 3;
                g += part;
                pen.x = (quarter - part) / 4;
            } else { ratio = scale / f.glyphScale; }
            if (g->size.x == 0) { return out; }
            float2 c = corner(v);
            out.position = clip(pen + (g->bearing + c * g->size) * ratio, f);
            out.uv = g->uv + c * g->size;
            out.isColored = g->isColored;
            out.fill.a *= shows;
            return out;
        }
        float2 size = m.size * scale;
        float2 corner0 = place + (m.origin + slide) * scale;
        out.radius = m.radius * scale;
        out.border = m.border > 0 ? max(1.0, m.border * scale) : 0;
        if (kind == bar) { out.part = mix(m.a, m.b, saturate(f.tells)); }
        if (kind == caret) {
            // -1: nothing to open, no sign of it.
            float open = mix(n.openFrom, n.openTo, f.moves);
            out.part = max(open, 0.0) * M_PI_2_F;
            shows *= saturate(1 + open);
        }
        if (kind == body) {
            float hover = int(m.node) == f.hovered ? f.hovering : int(m.node) == f.wasHovered ? 1 - f.hovering : 0;
            float chosen = int(m.node) == f.selected ? f.selecting : int(m.node) == f.wasSelected ? 1 - f.selecting : 0;
            out.stroke = mix(out.stroke, float4(0.353, 0.353, 0.369, 1), hover);
            out.stroke = mix(out.stroke, float4(1, 0.929, 0.784, 1), chosen);
            out.ring = chosen * 3 * scale;
            // A pale node is pale on black of its own: no dot of the ground shows through its name.
            out.plate = alpha(n, f);
        }
        float2 c = corner(v);
        float around = 1 + out.ring;
        out.extent = size / 2;
        out.at = (c - 0.5) * (size + 2 * around);
        out.position = clip(corner0 + size / 2 + out.at, f);
        out.fill.a *= shows;
        out.stroke.a *= shows;
        out.uv = 0;
        return out;
    }

    static float box(float2 p, float2 extent, float radius) {
        float r = min(radius, min(extent.x, extent.y));
        float2 q = abs(p) - extent + r;
        return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
    }
    static float4 over(float4 top, float4 under) { return top + under * (1 - top.a); }
    static float4 tint(float4 c, float cover) { return float4(c.rgb * c.a, c.a) * cover; }

    fragment float4 markFragment(Ink in [[stage_in]], texture2d<float> letters [[texture(0)]]) {
        if (in.kind == letter) {
            constexpr sampler soft(coord::pixel, filter::linear, address::clamp_to_edge);
            float4 texel = letters.sample(soft, in.uv);
            return in.isColored > 0 ? texel * in.fill.a : tint(in.fill, texel.a);
        }
        if (in.kind == caret) {
            // A triangle that points right, and turns down when its branch opens.
            float s = sin(in.part), c = cos(in.part);
            float2 p = float2(c * in.at.x + s * in.at.y, -s * in.at.x + c * in.at.y);
            float h = in.extent.x;
            float d = max(-p.x - h * 0.62, (p.x * 0.62 + abs(p.y) * 0.785) - h * 0.5);
            return tint(in.fill, saturate(0.5 - d));
        }
        float d = box(in.at, in.extent, in.radius);
        float inside = saturate(0.5 - d);
        if (in.kind == bar) {
            float2 at = in.at + in.extent;
            float width = in.extent.x * 2 * in.part;
            float filled = in.part <= 0.001 ? 0 : saturate(width - at.x + 0.5);
            return over(tint(in.fill, inside * filled), tint(in.stroke, inside * (1 - filled)));
        }
        float4 color = tint(in.fill, inside);
        if (in.border > 0) {
            float edge = saturate(0.5 - d) * saturate(0.5 + d + in.border);
            color = over(tint(in.stroke, edge), color * (1 - edge * in.stroke.a));
        }
        if (in.ring > 0) {
            float halo = saturate(0.5 + d) * saturate(0.5 - d + in.ring);
            color = over(color, tint(float4(1, 0.929, 0.784, 0.14 * in.stroke.a), halo));
        }
        return over(color, float4(0, 0, 0, inside * in.plate));
    }

    // MARK: the overview

    struct Dash { float4 position [[position]]; float shows [[flat]]; float2 at; float2 extent [[flat]]; float radius [[flat]]; float border [[flat]]; float4 fill [[flat]], stroke [[flat]]; };
    static Dash dash(uint v, float4 frame, constant Frame& f) {
        Dash out;
        float2 size = frame.zw * f.backing;
        out.extent = size / 2;
        out.at = (corner(v) - 0.5) * (size + 2);
        out.position = clip(frame.xy * f.backing + size / 2 + out.at, f);
        out.border = 0;
        out.radius = 0;
        out.stroke = 0;
        out.shows = f.mapShows;
        return out;
    }
    vertex Dash mapVertex(uint v [[vertex_id]], uint i [[instance_id]], constant Frame& f [[buffer(0)]],
                          constant Node* nodes [[buffer(1)]], constant uint* colors [[buffer(2)]]) {
        constant Node& n = nodes[i];
        float shows = alpha(n, f);
        float2 size = max(n.size * f.mapScale, float2(1, 0.75));
        float2 at = f.mapOrigin + (origin(n, f) + n.size / 2) * f.mapScale - size / 2;
        Dash out = dash(v, float4(at, size), f);
        out.fill = rgba(colors[i]);
        out.fill.a *= shows * mix(0.25, 1.0, lit(n, f));
        out.radius = 0.5 * f.backing;
        return out;
    }
    // The map's plate, then the window on it.
    vertex Dash mapPlateVertex(uint v [[vertex_id]], uint i [[instance_id]], constant Frame& f [[buffer(0)]]) {
        Dash out = dash(v, i == 0 ? f.map : f.window, f);
        out.fill = i == 0 ? float4(0.04, 0.04, 0.043, 1) : float4(1, 0.929, 0.784, 0.05);
        out.stroke = i == 0 ? float4(0.16, 0.16, 0.17, 1) : float4(1, 0.929, 0.784, 1);
        out.border = (i == 0 ? 1.0 : 1.5) * f.backing;
        out.radius = (i == 0 ? 10 : 3.5) * f.backing;
        return out;
    }
    fragment float4 dashFragment(Dash in [[stage_in]]) {
        float d = box(in.at, in.extent, in.radius);
        float4 color = tint(in.fill, saturate(0.5 - d));
        if (in.border > 0) {
            float edge = saturate(0.5 - d) * saturate(0.5 + d + in.border);
            color = over(tint(in.stroke, edge), color * (1 - edge));
        }
        return color * in.shows;
    }
    """
}
