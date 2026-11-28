const sides = ['left', 'right', 'top', 'bottom'];
const emptySpace = () => ({ left: 0, right: 0, top: 0, bottom: 0 });
const localBounds = (node, owner) => {
    try {
        const box = node.getBBox(), from = node.getScreenCTM(), to = owner.getScreenCTM();
        if (!from || !to || !box.height)
            return;
        const matrix = to.inverse().multiply(from);
        const points = [box.x, box.x + box.width].flatMap(x => [box.y, box.y + box.height]
            .map(y => ({ x: matrix.a * x + matrix.c * y + matrix.e, y: matrix.b * x + matrix.d * y + matrix.f })));
        const result = { left: Math.min(...points.map(p => p.x)), right: Math.max(...points.map(p => p.x)),
            top: Math.min(...points.map(p => p.y)), bottom: Math.max(...points.map(p => p.y)) };
        if (Object.values(result).every(Number.isFinite))
            return result;
    }
    catch { }
};
export const createPptxAxisLayout = (surface) => {
    const view = surface.ownerDocument.defaultView;
    let internal, originalPadding, wrappedPadding, originalMax, wrappedMax;
    let frame = 0, timer = 0, deadline = 0, stopped = false, flushing = false, passes = 0, inputKey = '', fitKey = '', observations = 0;
    const extra = emptySpace();
    const measured = new Map();
    const observed = new Map();
    const observer = view.ResizeObserver ? new view.ResizeObserver(entries => {
        let changed = false, firstDelivery = false;
        for (const { target, contentRect } of entries) {
            const node = target;
            const previous = observed.get(node);
            if (contentRect.height && previous) {
                const first = previous.width === undefined;
                firstDelivery || (firstDelivery = first);
                const resized = first || Math.abs(previous.width - contentRect.width) > 1 / 32
                    || Math.abs(previous.height - contentRect.height) > 1 / 32;
                changed || (changed = !first && previous.text === node.textContent && resized);
                if (resized || previous.text !== node.textContent)
                    observed.set(node, { width: contentRect.width, height: contentRect.height, text: node.textContent });
            }
        }
        if ((!changed && !firstDelivery) || stopped)
            return;
        if (!changed) {
            if (!timer && !frame)
                schedule(Number(internal === null || internal === void 0 ? void 0 : internal.config.transition_duration) || 0, false);
            return;
        }
        const external = surface.dataset.pptxChartLayoutStatus !== 'pending';
        if (external) {
            Object.assign(extra, emptySpace());
            measured.clear();
            inputKey = fitKey = '';
        }
        if (external || (!timer && !frame))
            schedule(Number(internal === null || internal === void 0 ? void 0 : internal.config.transition_duration) || 0, external);
    }) : undefined;
    const visible = (node) => view.getComputedStyle(node).visibility !== 'hidden';
    const diagnostic = (status, overflow = emptySpace()) => {
        surface.dataset.pptxChartLayoutStatus = status;
        surface.dataset.pptxChartLayoutDiagnostic = JSON.stringify({ passes, observations, overflow });
    };
    const canReserve = (side) => {
        if (Number.isFinite(internal.config[`padding_${side}`]) || internal.config.padding === false)
            return false;
        const id = side === 'bottom' ? (internal.config.axis_rotated ? 'y' : 'x')
            : side === 'top' && internal.config.axis_rotated ? 'y2' : undefined;
        return !id || !Number.isFinite(internal.config[`axis_${id}_height`]);
    };
    const ticks = () => [...surface.querySelectorAll('.bb-axis .tick text')].filter(visible);
    const updateMeasurements = () => {
        let changed = false;
        const live = new Set(surface.querySelectorAll('.bb-axis .tick text'));
        for (const node of observed.keys())
            if (!live.has(node)) {
                observer === null || observer === void 0 ? void 0 : observer.unobserve(node);
                observed.delete(node);
            }
        for (const node of live) {
            if (!observed.has(node)) {
                observed.set(node, { text: node.textContent });
                observer === null || observer === void 0 ? void 0 : observer.observe(node);
            }
        }
        for (const id of ['x', 'y', 'y2']) {
            if (internal.config[`axis_${id}_show`] === false)
                continue;
            const nodes = [...surface.querySelectorAll(`.bb-axis-${id} .tick text`)];
            const boxes = nodes.map(node => { try {
                return node.getBBox();
            }
            catch {
                return undefined;
            } });
            if (!boxes.length || boxes.some(box => !(box === null || box === void 0 ? void 0 : box.height)))
                continue;
            const next = { width: Math.max(...boxes.map(box => box.width)),
                height: Math.max(...boxes.map(box => box.height)), ticks: boxes.map(box => box.width) };
            const previous = measured.get(id);
            const fingerprint = (value) => JSON.stringify(value, (_key, n) => typeof n === 'number' ? Math.round(n * 100) : n);
            changed || (changed = !previous || fingerprint(previous) !== fingerprint(next));
            measured.set(id, next);
        }
        return changed;
    };
    const containClips = (svg) => {
        var _a, _b, _c;
        const records = new Map();
        for (const node of surface.querySelectorAll('.bb-axis text')) {
            if (!visible(node))
                continue;
            for (let owner = node; owner && owner !== surface; owner = owner.parentElement) {
                const id = (_a = /#([^"')]+)["']?\)/.exec(view.getComputedStyle(owner).clipPath || '')) === null || _a === void 0 ? void 0 : _a[1];
                const clip = id && ((_b = [...svg.querySelectorAll('clipPath')].find(value => value.id === id)) === null || _b === void 0 ? void 0 : _b.querySelector('rect'));
                if (!clip || !owner.getScreenCTM)
                    continue;
                const box = localBounds(node, owner);
                if (!box)
                    continue;
                let record = records.get(clip);
                if (!record) {
                    const old = clip.getBBox();
                    record = { bounds: { left: old.x, right: old.x + old.width, top: old.y, bottom: old.y + old.height },
                        owner: owner, axis: owner.classList.contains('bb-axis') };
                    records.set(clip, record);
                }
                record.bounds.left = Math.min(record.bounds.left, box.left);
                record.bounds.top = Math.min(record.bounds.top, box.top);
                record.bounds.right = Math.max(record.bounds.right, box.right);
                record.bounds.bottom = Math.max(record.bounds.bottom, box.bottom);
            }
        }
        for (const [clip, { bounds, owner, axis }] of records) {
            if (axis) {
                const transform = (_c = owner.getScreenCTM()) === null || _c === void 0 ? void 0 : _c.inverse().multiply(svg.getScreenCTM());
                if (!transform)
                    continue;
                const corners = [0, internal.state.current.width].flatMap(x => [0, internal.state.current.height]
                    .map(y => ({ x: transform.a * x + transform.c * y + transform.e, y: transform.b * x + transform.d * y + transform.f })));
                bounds.left = Math.max(bounds.left, Math.min(...corners.map(p => p.x)));
                bounds.right = Math.min(bounds.right, Math.max(...corners.map(p => p.x)));
                bounds.top = Math.max(bounds.top, Math.min(...corners.map(p => p.y)));
                bounds.bottom = Math.min(bounds.bottom, Math.max(...corners.map(p => p.y)));
            }
            clip.setAttribute('x', String(bounds.left));
            clip.setAttribute('y', String(bounds.top));
            clip.setAttribute('width', String(Math.max(0, bounds.right - bounds.left)));
            clip.setAttribute('height', String(Math.max(0, bounds.bottom - bounds.top)));
        }
    };
    const measure = () => {
        frame = 0;
        if (stopped || !internal)
            return;
        observations++;
        const svg = surface.querySelector('svg');
        if (!svg || !svg.getBoundingClientRect().width) {
            diagnostic('hidden');
            return;
        }
        const key = JSON.stringify([internal.state.current.width, internal.state.current.height,
            internal.config.padding, internal.config.axis_rotated, internal.config.legend_show, internal.config.legend_position,
            sides.map(side => internal.config[`padding_${side}`]),
            ['x', 'y', 'y2'].map(id => [internal.config[`axis_${id}_show`], internal.config[`axis_${id}_height`], internal.config[`axis_${id}_tick_rotate`]]),
            internal.config.axis_x_categories,
            ['x', 'y', 'y2'].map(id => {
                const node = surface.querySelector(`.bb-axis-${id} text`);
                return node ? view.getComputedStyle(node).font : '';
            })]);
        if (inputKey && key !== inputKey && Object.values(extra).some(value => value > 0)) {
            if (passes >= 8 || observations >= 16) {
                containClips(svg);
                diagnostic('layout-limit');
                return;
            }
            passes++;
            inputKey = key;
            Object.assign(extra, emptySpace());
            measured.clear();
            flushing = true;
            try {
                internal.api.flush();
            }
            finally {
                flushing = false;
            }
            schedule(Number(internal.config.transition_duration) || 0, false);
            return;
        }
        inputKey = key;
        const changed = updateMeasurements(), overflow = emptySpace();
        const legend = surface.querySelector('.bb-legend');
        const legendBox = legend && internal.config.legend_show && !internal.state.isLegendInset ? localBounds(legend, svg) : undefined;
        const glyphs = [];
        for (const node of ticks()) {
            const box = localBounds(node, svg);
            if (!box)
                continue;
            glyphs.push(box);
            overflow.left = Math.max(overflow.left, -box.left);
            overflow.right = Math.max(overflow.right, box.right - internal.state.current.width);
            overflow.top = Math.max(overflow.top, -box.top);
            overflow.bottom = Math.max(overflow.bottom, box.bottom - internal.state.current.height);
            if (legendBox && box.right > legendBox.left && box.left < legendBox.right && box.top < legendBox.bottom && box.bottom > legendBox.top) {
                const side = internal.state.isLegendRight ? 'right' : 'bottom';
                overflow[side] = Math.max(overflow[side], side === 'right' ? box.right - legendBox.left : box.bottom - legendBox.top);
            }
        }
        const outside = sides.filter(side => overflow[side] > 0.1);
        const blocked = outside.some(side => !canReserve(side));
        const next = { ...extra };
        for (const side of outside)
            if (canReserve(side))
                next[side] += Math.ceil(overflow[side]);
        const impossible = internal.state.width - (next.left - extra.left) - (next.right - extra.right) <= 0
            || internal.state.height - (next.top - extra.top) - (next.bottom - extra.bottom) <= 0;
        if ((changed || outside.length) && !blocked && !impossible && passes < 8 && observations < 16) {
            fitKey = '';
            Object.assign(extra, next);
            passes++;
            flushing = true;
            try {
                internal.api.flush();
            }
            finally {
                flushing = false;
            }
            schedule(Number(internal.config.transition_duration) || 0, false);
            return;
        }
        const geometry = JSON.stringify([legendBox, glyphs], (_key, value) => typeof value === 'number' ? Math.round(value * 100) / 100 : value);
        if (!outside.length && fitKey !== geometry && observations < 16) {
            fitKey = geometry;
            schedule(Number(internal.config.transition_duration) || 0, false);
            return;
        }
        containClips(svg);
        diagnostic(outside.length ? (blocked ? 'explicit-space-overflow' : impossible ? 'insufficient-space' : 'layout-limit')
            : fitKey === geometry ? 'contained' : 'layout-limit', overflow);
    };
    const schedule = (duration = 0, external = true) => {
        if (stopped || flushing || !internal || !view.requestAnimationFrame)
            return;
        if (external) {
            passes = 0;
            observations = 0;
            fitKey = '';
        }
        diagnostic('pending');
        deadline = Math.max(deadline, Date.now() + Math.max(0, duration));
        if (timer)
            view.clearTimeout(timer);
        if (frame)
            view.cancelAnimationFrame(frame);
        timer = view.setTimeout(() => { timer = 0; deadline = 0; frame = view.requestAnimationFrame(measure); }, Math.max(0, deadline - Date.now()));
    };
    return {
        init(value) {
            if (!(value === null || value === void 0 ? void 0 : value.axis) || typeof value.getCurrentPaddingByDirection !== 'function' || !surface.querySelectorAll)
                return;
            internal = value;
            originalPadding = internal.getCurrentPaddingByDirection;
            wrappedPadding = function (side, ...args) {
                if (side === 'right' && measured.has('x') && canReserve(side))
                    args[1] = false;
                return originalPadding.call(this, side, ...args) + (canReserve(side) ? extra[side] || 0 : 0);
            };
            internal.getCurrentPaddingByDirection = wrappedPadding;
            originalMax = internal.axis.getMaxTickSize;
            wrappedMax = function (id, ...args) {
                const result = originalMax.call(this, id, ...args), exact = measured.get(id);
                if (!exact || internal.config[`axis_${id}_show`] === false)
                    return result;
                return Object.assign(result, { width: exact.width, height: exact.height,
                    ...(id === 'x' ? { ticks: exact.ticks.slice() } : {}) });
            };
            internal.axis.getMaxTickSize = wrappedMax;
            schedule(Number(internal.config.transition_duration) || 0);
        },
        redraw: (duration, internalRedraw = false) => schedule(Math.max(duration || 0, Number(internal === null || internal === void 0 ? void 0 : internal.config.transition_duration) || 0), !internalRedraw),
        invalidate() { Object.assign(extra, emptySpace()); measured.clear(); inputKey = fitKey = ''; },
        destroy() {
            stopped = true;
            observer === null || observer === void 0 ? void 0 : observer.disconnect();
            observed.clear();
            if (timer)
                view.clearTimeout(timer);
            if (frame)
                view.cancelAnimationFrame(frame);
            if (internal && internal.getCurrentPaddingByDirection === wrappedPadding)
                internal.getCurrentPaddingByDirection = originalPadding;
            if ((internal === null || internal === void 0 ? void 0 : internal.axis) && internal.axis.getMaxTickSize === wrappedMax)
                internal.axis.getMaxTickSize = originalMax;
            measured.clear();
            internal = undefined;
            if (surface.dataset) {
                delete surface.dataset.pptxChartLayoutStatus;
                delete surface.dataset.pptxChartLayoutDiagnostic;
            }
        },
    };
};
