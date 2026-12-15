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
  pivots: Point[];
  zones: [Point, Point][];
  adjusted: boolean;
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

export function overlays(chart: Chart, s: Series, pen: boolean, zone: boolean) {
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
}
