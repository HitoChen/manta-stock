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
  createPointFigures: ({ coordinates: [a, b] }) => ({
    type: "rect",
    attrs: { x: a.x, y: b.y, width: b.x - a.x, height: a.y - b.y },
    styles: {
      style: "stroke_fill",
      color: "rgba(241,151,36,.10)",
      borderColor: "#dc902f",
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
    const { text, buy } = overlay.extendData;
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
          backgroundColor: buy ? "#c22d41" : "#007d69",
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
  const upColor = "#d53646",
    downColor = "#008970";
  const chart = init(node, {
    locale: "zh-CN",
    timezone: "Asia/Shanghai",
    styles: {
      grid: { horizontal: { color: "#edf0f4" }, vertical: { show: false } },
      candle: {
        bar: {
          upColor,
          downColor,
          upBorderColor: upColor,
          downBorderColor: downColor,
          upWickColor: upColor,
          downWickColor: downColor,
        },
        priceMark: { last: { upColor, downColor } },
      },
      indicator: { bars: [{ upColor, downColor }] },
    },
  })!;
  chart.setPriceVolumePrecision(3, 0);
  chart.createIndicator("VOL", false, { height: 88 });
  chart.createIndicator("MACD", false, { height: 105 });
  return chart;
}

export function overlays(
  chart: Chart,
  s: Analysis,
  pen: boolean,
  zone: boolean,
  labels: boolean,
) {
  chart.removeOverlay();
  const point = ([timestamp, value]: Point) => ({ timestamp, value });
  if (zone)
    for (const pair of s.zones)
      chart.createOverlay({
        name: "mantaZone",
        lock: true,
        points: pair.map(point),
      });
  if (pen)
    s.pivots.slice(1).forEach((p, i) =>
      chart.createOverlay({
        name: "segment",
        lock: true,
        points: [point(s.pivots[i]), point(p)],
        styles: {
          line: {
            color: "#365ccb",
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
        },
      });
    }
  }
}
