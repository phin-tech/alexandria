<script lang="ts">
  import type { Chart } from '../types';

  let { block }: { block: Chart } = $props();

  const WIDTH = 680;
  const HEIGHT = 320;
  const PAD_LEFT = 68;
  const PAD_RIGHT = 24;
  const PAD_TOP = 32;
  const PAD_BOTTOM = 54;
  const PLOT_W = WIDTH - PAD_LEFT - PAD_RIGHT;
  const PLOT_H = HEIGHT - PAD_TOP - PAD_BOTTOM;

  function formatNumber(n: number): string {
    if (!Number.isFinite(n)) return '0';
    const abs = Math.abs(n);
    if (abs >= 1_000_000) return `${(n / 1_000_000).toFixed(1).replace(/\.0$/, '')}M`;
    if (abs >= 10_000) return `${(n / 1_000).toFixed(1).replace(/\.0$/, '')}k`;
    if (Number.isInteger(n)) return String(n);
    return n.toFixed(2).replace(/\.?0+$/, '');
  }

  function truncateLabel(label: string, maxLen: number): string {
    if (label.length <= maxLen) return label;
    return `${label.slice(0, Math.max(1, maxLen - 1))}…`;
  }

  function niceStep(range: number, targetTicks: number): number {
    if (!Number.isFinite(range) || range <= 0) return 1;
    const rough = range / Math.max(1, targetTicks);
    const pow10 = Math.pow(10, Math.floor(Math.log10(rough)));
    const frac = rough / pow10;
    let nice: number;
    if (frac <= 1) nice = 1;
    else if (frac <= 2) nice = 2;
    else if (frac <= 5) nice = 5;
    else nice = 10;
    return nice * pow10;
  }

  const computed = $derived.by(() => {
    const categories: string[] = [];
    const seen = new Set<string>();
    const allValues: number[] = [];

    for (const s of block.series) {
      for (const pt of s.points) {
        if (!Number.isFinite(pt.value)) continue;
        allValues.push(pt.value);
        if (!seen.has(pt.label)) {
          seen.add(pt.label);
          categories.push(pt.label);
        }
      }
    }

    if (categories.length === 0 || allValues.length === 0) {
      return null;
    }

    const rawMin = Math.min(...allValues);
    const rawMax = Math.max(...allValues);
    const domainMin = Math.min(0, rawMin);
    let domainMax = Math.max(0, rawMax);
    if (domainMax === domainMin) {
      domainMax = domainMin + 1;
    }

    const step = niceStep(domainMax - domainMin, 4);
    const tickMin = Math.floor(domainMin / step) * step;
    const tickMax = Math.ceil(domainMax / step) * step;
    const span = tickMax - tickMin || 1;

    const ticks: { value: number; y: number; label: string }[] = [];
    const count = Math.min(12, Math.round((tickMax - tickMin) / step));
    for (let i = 0; i <= count; i++) {
      const value = tickMin + i * step;
      const y = PAD_TOP + PLOT_H - ((value - tickMin) / span) * PLOT_H;
      ticks.push({ value, y, label: formatNumber(value) });
    }

    const valueToY = (v: number): number =>
      PAD_TOP + PLOT_H - ((v - tickMin) / span) * PLOT_H;

    const zeroY = Math.min(PAD_TOP + PLOT_H, Math.max(PAD_TOP, valueToY(0)));
    const slotW = PLOT_W / categories.length;
    const maxLabelChars = Math.max(6, Math.floor(slotW / 7));

    const categoryMeta = categories.map((label, idx) => ({
      label,
      displayLabel: truncateLabel(label, maxLabelChars),
      x:
        block.chart_type === 'line'
          ? categories.length === 1
            ? PAD_LEFT + PLOT_W / 2
            : PAD_LEFT + (idx / (categories.length - 1)) * PLOT_W
          : PAD_LEFT + idx * slotW + slotW / 2,
    }));

    // Build lookup maps per series
    const seriesMaps = block.series.map((s) => {
      const map = new Map<string, number>();
      for (const pt of s.points) {
        if (Number.isFinite(pt.value)) {
          map.set(pt.label, pt.value);
        }
      }
      return { name: s.name, map };
    });

    const totalBars = block.series.length * categories.length;
    const showBarLabels = totalBars <= 12;

    const bars: {
      seriesIdx: number;
      seriesName: string;
      label: string;
      value: number;
      x: number;
      y: number;
      width: number;
      height: number;
      labelY: number;
    }[] = [];

    if (block.chart_type === 'bar') {
      const seriesCount = Math.max(1, seriesMaps.length);
      const groupW = Math.min(slotW * 0.72, 110 * seriesCount);
      const gap = seriesCount > 1 ? 4 : 0;
      const barW = Math.max(3, (groupW - gap * (seriesCount - 1)) / seriesCount);

      categories.forEach((cat, cIdx) => {
        const groupLeft = PAD_LEFT + cIdx * slotW + (slotW - (barW * seriesCount + gap * (seriesCount - 1))) / 2;
        seriesMaps.forEach((s, sIdx) => {
          const val = s.map.get(cat);
          if (val === undefined) return;
          const vy = valueToY(val);
          const y = val >= 0 ? vy : zeroY;
          const height = Math.max(1, Math.abs(zeroY - vy));
          const x = groupLeft + sIdx * (barW + gap);
          const labelY = val >= 0 ? Math.max(PAD_TOP - 6, y - 5) : Math.min(PAD_TOP + PLOT_H + 12, y + height + 12);
          bars.push({
            seriesIdx: sIdx,
            seriesName: s.name,
            label: cat,
            value: val,
            x,
            y,
            width: barW,
            height,
            labelY,
          });
        });
      });
    }

    const lines: {
      seriesIdx: number;
      seriesName: string;
      polyline: string;
      points: { label: string; value: number; cx: number; cy: number }[];
    }[] = [];

    if (block.chart_type === 'line') {
      const xInset = categories.length === 1 ? 0 : Math.min(28, slotW * 0.25);
      const usableW = Math.max(1, PLOT_W - xInset * 2);

      // Keep x labels aligned with line points
      categories.forEach((_, idx) => {
        const entry = categoryMeta[idx];
        if (!entry) return;
        entry.x =
          categories.length === 1
            ? PAD_LEFT + PLOT_W / 2
            : PAD_LEFT + xInset + (idx / (categories.length - 1)) * usableW;
      });

      seriesMaps.forEach((s, sIdx) => {
        const pts: { label: string; value: number; cx: number; cy: number }[] = [];
        categories.forEach((cat, idx) => {
          const val = s.map.get(cat);
          const meta = categoryMeta[idx];
          if (val === undefined || !meta) return;
          pts.push({
            label: cat,
            value: val,
            cx: meta.x,
            cy: valueToY(val),
          });
        });
        lines.push({
          seriesIdx: sIdx,
          seriesName: s.name,
          polyline: pts.map((p) => `${p.cx.toFixed(1)},${p.cy.toFixed(1)}`).join(' '),
          points: pts,
        });
      });
    }

    const descParts = seriesMaps.map((s) => {
      const pairs = categories
        .map((c) => {
          const v = s.map.get(c);
          return v === undefined ? null : `${c}: ${formatNumber(v)}${block.unit ? ` ${block.unit}` : ''}`;
        })
        .filter((x): x is string => x !== null)
        .join(', ');
      return `${s.name} (${pairs})`;
    });

    return {
      ticks,
      zeroY,
      categoryMeta,
      bars,
      lines,
      showBarLabels,
      summaryDesc: block.caption ?? descParts.join('; '),
    };
  });

  const titleId = $derived(`${block.id}-chart-title`);
  const descId = $derived(`${block.id}-chart-desc`);
  const unitSuffix = $derived(block.unit ? ` ${block.unit}` : '');
</script>

<figure class="chart-block" id={block.id} data-node-id={block.id}>
  {#if block.title}
    <div class="chart-title">{block.title}</div>
  {/if}

  {#if computed}
    <svg
      class="chart-svg"
      viewBox="0 0 {WIDTH} {HEIGHT}"
      role="img"
      aria-labelledby="{titleId} {descId}"
    >
      <title id={titleId}>{block.title ?? `${block.chart_type} chart`}</title>
      <desc id={descId}>{computed.summaryDesc}</desc>

      {#if block.unit}
        <text class="chart-unit-label" x={PAD_LEFT} y={16}>{block.unit}</text>
      {/if}

      {#each computed.ticks as tick}
        <line
          class="chart-gridline"
          x1={PAD_LEFT}
          y1={tick.y.toFixed(1)}
          x2={WIDTH - PAD_RIGHT}
          y2={tick.y.toFixed(1)}
        />
        <text
          class="chart-tick-label"
          x={PAD_LEFT - 10}
          y={(tick.y + 4).toFixed(1)}
          text-anchor="end"
        >{tick.label}</text>
      {/each}

      <!-- Baseline & Y-axis -->
      <line
        class="chart-axis"
        x1={PAD_LEFT}
        y1={computed.zeroY.toFixed(1)}
        x2={WIDTH - PAD_RIGHT}
        y2={computed.zeroY.toFixed(1)}
      />
      <line
        class="chart-axis"
        x1={PAD_LEFT}
        y1={PAD_TOP}
        x2={PAD_LEFT}
        y2={PAD_TOP + PLOT_H}
      />

      {#if block.chart_type === 'bar'}
        {#each computed.bars as bar}
          <rect
            class="chart-bar chart-series-{bar.seriesIdx % 5}"
            x={bar.x.toFixed(1)}
            y={bar.y.toFixed(1)}
            width={bar.width.toFixed(1)}
            height={bar.height.toFixed(1)}
          >
            <title>{bar.seriesName} — {bar.label}: {formatNumber(bar.value)}{unitSuffix}</title>
          </rect>
          {#if computed.showBarLabels}
            <text
              class="chart-value-label"
              x={(bar.x + bar.width / 2).toFixed(1)}
              y={bar.labelY.toFixed(1)}
              text-anchor="middle"
            >{formatNumber(bar.value)}</text>
          {/if}
        {/each}
      {:else}
        {#each computed.lines as line}
          {#if line.points.length >= 2}
            <polyline
              class="chart-line chart-series-{line.seriesIdx % 5}"
              points={line.polyline}
            />
          {/if}
          {#each line.points as pt}
            <circle
              class="chart-point chart-series-{line.seriesIdx % 5}"
              cx={pt.cx.toFixed(1)}
              cy={pt.cy.toFixed(1)}
              r="4.25"
            >
              <title>{line.seriesName} — {pt.label}: {formatNumber(pt.value)}{unitSuffix}</title>
            </circle>
          {/each}
        {/each}
      {/if}

      {#each computed.categoryMeta as cat}
        <text
          class="chart-tick-label"
          x={cat.x.toFixed(1)}
          y={PAD_TOP + PLOT_H + 22}
          text-anchor="middle"
        >{cat.displayLabel}</text>
      {/each}
    </svg>

    {#if block.series.length > 0}
      <div class="chart-legend" aria-label="Chart legend">
        {#each block.series as s, sIdx}
          <span class="chart-legend-item">
            <span class="chart-legend-swatch swatch-{sIdx % 5}" aria-hidden="true"></span>
            <span>{s.name}</span>
          </span>
        {/each}
      </div>
    {/if}
  {:else}
    <p class="chart-empty">No numeric data available for this chart.</p>
  {/if}

  {#if block.caption}
    <figcaption class="chart-caption">{block.caption}</figcaption>
  {/if}
</figure>
