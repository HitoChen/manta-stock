import {
  LineType,
  init,
  registerOverlay,
  type KLineData,
  type Chart,
} from "klinecharts";

type Point = [number, number];
export type Series = {
  name: string;
  bars: KLineData[];
  adjusted: boolean;
  standard: Analysis;
  strict: Analysis;
  chanpy_standard: Analysis;
  chanpy_strict: Analysis;
};
export type Analysis = {
  pivots: Point[];
  zones: [Point, Point][];
  signals: { point: Point; kind: string; buy: boolean }[];
  alert: {
    tone: "buy" | "sell" | "neutral";
    tag: string;
    message: string;
  } | null;
  provisional: boolean;
};

registerOverlay({
  name: "mantaZone",
  totalStep: 3,
  createPointFigures: ({ coordinates: [a, b], overlay }) => ({
    type: "rect",
    attrs: { x: a.x, y: b.y, width: b.x - a.x, height: a.y - b.y },
    styles: {
      style: "stroke_fill",
      color: overlay.extendData.dark ? "rgba(255,184,86,.14)" : "rgba(241,151,36,.10)",
      borderColor: overlay.extendData.dark ? "#ffb856" : "#dc902f",
      borderSize: 1,
    },
  }),
});

registerOverlay({
  name: "czscSignal",
  totalStep: 2,
  createPointFigures: ({ coordinates: [p], overlay, bounding }) => {
    if (
      !p ||
      p.x < 0 ||
      p.x > bounding.width ||
      p.y < 0 ||
      p.y > bounding.height
    )
      return [];
    const { text, buy, dark } = overlay.extendData;
    const half = text.length * 6 + 6;
    const below = p.y < 32 || (buy && p.y < bounding.height - 32);
    return [
      {
        type: "text",
        ignoreEvent: true,
        attrs: {
          x: Math.max(half, Math.min(p.x, bounding.width - half)),
          y: p.y + (below ? 8 : -8),
          text,
          align: "center",
          baseline: below ? "top" : "bottom",
        },
        styles: {
          color: "#fff",
          backgroundColor: dark
            ? buy ? "#b62d49" : "#007361"
            : buy ? "#c22d41" : "#007d69",
          size: 11,
          weight: 600,
          borderRadius: 4,
          paddingTop: 3,
          paddingBottom: 3,
          paddingLeft: 5,
          paddingRight: 5,
        },
      },
    ];
  },
});

export function makeChart(node: HTMLElement) {
  const chart = init(node, { locale: "zh-CN", timezone: "Asia/Shanghai" })!;
  chart.setPriceVolumePrecision(3, 0);
  return chart;
}

export function applyChartTheme(chart: Chart, dark: boolean) {
  const css = getComputedStyle(document.documentElement);
  const upColor = css.getPropertyValue("--up").trim();
  const downColor = css.getPropertyValue("--down").trim();
  const text = { color: css.getPropertyValue("--muted").trim() };
  const axis = { tickText: text };
  chart.setStyles(dark ? "dark" : "light");
  chart.setStyles({
    xAxis: axis,
    yAxis: axis,
    separator: { color: dark ? "#344159" : "#ddd" },
    grid: {
      horizontal: { color: dark ? "#263247" : "#edf0f4" },
      vertical: { show: false },
    },
    candle: {
      bar: {
        upColor, downColor,
        upBorderColor: upColor, downBorderColor: downColor,
        upWickColor: upColor, downWickColor: downColor,
      },
      priceMark: { last: { upColor, downColor } },
      tooltip: { text },
    },
    indicator: {
      bars: [{ upColor, downColor }],
      lines: (dark
        ? ["#ffb454", "#cb9aff", "#65aeff", "#ff77ab", "#38d6d5"]
        : ["#ff9600", "#935ebd", "#1677ff", "#e11d74", "#01c5c4"]
      ).map((color) => ({ color })),
      tooltip: { offsetTop: 10, text },
    },
  });
}

export function indicatorPanes(chart: Chart) {
  const heights = { VOL: 88, MACD: 105 };
  function remove(id: keyof typeof heights) {
    const height = chart.getSize(id)?.height;
    if (height) heights[id] = height;
    chart.removeIndicator(id);
  }
  return (volume: boolean, macd: boolean) => {
    const addingVolume = volume && !chart.getDom("VOL");
    // KLineChart appends new subpanes. Keep volume above MACD on restore.
    if ((!macd || addingVolume) && chart.getDom("MACD")) remove("MACD");
    if (!volume && chart.getDom("VOL")) remove("VOL");
    if (addingVolume)
      chart.createIndicator("VOL", false, { id: "VOL", height: heights.VOL });
    if (macd && !chart.getDom("MACD"))
      chart.createIndicator("MACD", false, {
        id: "MACD",
        height: heights.MACD,
      });
  };
}

export function overlays(
  chart: Chart,
  s: Analysis,
  pen: boolean,
  zone: boolean,
  labels: boolean,
  dark: boolean,
) {
  chart.removeOverlay();
  const point = ([timestamp, value]: Point) => ({ timestamp, value });
  if (zone)
    for (const pair of s.zones)
      chart.createOverlay({
        name: "mantaZone",
        lock: true,
        points: pair.map(point),
        extendData: { dark },
      });
  if (pen)
    s.pivots.slice(1).forEach((p, i) =>
      chart.createOverlay({
        name: "segment",
        lock: true,
        points: [point(s.pivots[i]), point(p)],
        styles: {
          line: {
            color: dark ? "#86aaff" : "#365ccb",
            size: 1.6,
            style:
              s.provisional && i === s.pivots.length - 2
                ? LineType.Dashed
                : LineType.Solid,
          },
        },
      }),
    );

  if (labels) {
    const groups = new Map<
      number,
      { point: Point; buy: boolean; labels: string[] }
    >();
    for (const signal of s.signals) {
      const ts = signal.point[0];
      const group = groups.get(ts) ?? {
        point: signal.point,
        buy: signal.buy,
        labels: [] as string[],
      };
      group.labels.push(signal.kind);
      groups.set(ts, group);
    }
    for (const [ts, group] of groups) {
      const pending = s.provisional && s.pivots.at(-1)?.[0] === ts;
      chart.createOverlay({
        name: "czscSignal",
        lock: true,
        points: [point(group.point)],
        extendData: {
          text: group.labels.join("·") + (pending ? "?" : ""),
          buy: group.buy,
          dark,
        },
      });
    }
  }
}

// KLineChart redraws multiple canvas layers asynchronously. Keep the last
// painted frame over the chart until the replacement has had a paint cycle.
export function transitionChart(
  host: HTMLElement,
  snapshot: HTMLCanvasElement,
) {
  snapshot.getAnimations().forEach((a) => a.cancel());
  if (matchMedia("(prefers-reduced-motion: reduce)").matches) return;
  const bounds = host.getBoundingClientRect();
  const ctx = snapshot.getContext("2d");
  if (!ctx || !bounds.width || !bounds.height) return;
  const scale = window.devicePixelRatio || 1;
  snapshot.width = Math.ceil(bounds.width * scale);
  snapshot.height = Math.ceil(bounds.height * scale);
  ctx.scale(scale, scale);
  ctx.fillStyle = getComputedStyle(document.body).backgroundColor;
  ctx.fillRect(0, 0, bounds.width, bounds.height);
  for (const layer of host.querySelectorAll("canvas")) {
    if (!layer.width || !layer.height) continue;
    const rect = layer.getBoundingClientRect();
    ctx.drawImage(
      layer,
      rect.left - bounds.left,
      rect.top - bounds.top,
      rect.width,
      rect.height,
    );
  }
  const fade = snapshot.animate([{ opacity: 1 }, { opacity: 0 }], {
    delay: 40,
    duration: 180,
    easing: "ease-out",
    fill: "backwards",
  });
  fade.onfinish = () => {
    snapshot.width = 0;
    snapshot.height = 0;
  };
}
