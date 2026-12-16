//! CZSC provides strokes, zones, historical signals and MACD. The strict
//! acceptance rule and unconfirmed alert thresholds are local to MantaStock.
use super::{Candle, Point, RawBar, Serialize};
use czsc_core::{
    analyze::{CZSC, utils::get_zs_seq},
    objects::{bi::BI, direction::Direction, mark::Mark},
};
use czsc_signals::{
    cxt::{
        cxt_first_buy_v221126, cxt_first_sell_v221126, cxt_second_bs_v230320, cxt_third_bs_v230318,
    },
    params::ParamView,
    types::TaCache,
    utils::ta::calc_macd,
};
use std::collections::HashMap;

fn accepts(bi: &BI) -> bool {
    let first = bi.bars.first().and_then(|b| b.elements.first());
    let last = bi.bars.last().and_then(|b| b.elements.last());
    let (top, bottom) = if bi.fx_a.mark == Mark::G {
        (&bi.fx_a, &bi.fx_b)
    } else {
        (&bi.fx_b, &bi.fx_a)
    };
    matches!((first,last),(Some(a),Some(b)) if b.id-a.id>=6) && top.low > bottom.high
}

// Undo one CZSC stroke without duplicating the two shared end-fractal bars.
fn restore_last(engine: &mut CZSC) {
    let mut candidate = engine.bi_list.pop().expect("stroke to restore");
    let shared = candidate.fx_b.elements[0].dt;
    candidate.bars.retain(|b| b.dt < shared);
    candidate.bars.append(&mut engine.bars_ubi);
    engine.bars_ubi = candidate.bars;
}

pub(super) fn strict_czsc(raw: &[RawBar]) -> CZSC {
    let mut engine = CZSC::new(vec![raw[0].clone()], raw.len(), 5);
    for bar in &raw[1..] {
        let count = engine.bi_list.len();
        engine.update_bar(bar.clone());
        if engine.bi_list.len() > count && !accepts(&engine.bi_list[count]) {
            restore_last(&mut engine);
            // update_bar checked the new candidate for invalidation. Once
            // rejected, the same candle can also break the preceding stroke.
            if let (Some(bi), Some(tail)) = (engine.bi_list.last(), engine.bars_ubi.last())
                && match bi.direction {
                    Direction::Up => tail.high > bi.get_high(),
                    Direction::Down => tail.low < bi.get_low(),
                }
            {
                restore_last(&mut engine);
            }
        }
    }
    engine
}

#[derive(Serialize)]
pub(super) struct Analysis {
    pub(super) pivots: Vec<Point>,
    pub(super) zones: Vec<(Point, Point)>,
    pub(super) signals: Vec<Signal>,
    pub(super) alert: Option<Alert>,
    pub(super) provisional: bool,
}
#[derive(Serialize, Debug)]
pub(super) struct Signal {
    pub(super) point: Point,
    pub(super) kind: String,
    pub(super) buy: bool,
}
#[derive(Serialize)]
pub(super) struct Alert {
    tag: &'static str,
    tone: &'static str,
    message: String,
}

#[derive(Clone, Copy)]
pub(super) struct Pivot {
    pub(super) i: usize,
    pub(super) price: f64,
    pub(super) top: bool,
}
pub(super) struct Zone {
    pub(super) start: usize,
    pub(super) low: f64,
    pub(super) high: f64,
}

fn signals(engine: &CZSC) -> Vec<Signal> {
    let mut cache = TaCache::default();
    let mut out = Vec::new();
    for (i, bi) in engine.bi_list.iter().enumerate() {
        // di is one-based from the last stroke, not from the last raw candle.
        let args = HashMap::from([(
            "di".to_string(),
            serde_json::json!(engine.bi_list.len() - i),
        )]);
        let params = ParamView::new(&args);
        for signal in [
            cxt_first_buy_v221126(engine, &params, &mut cache),
            cxt_first_sell_v221126(engine, &params, &mut cache),
            cxt_second_bs_v230320(engine, &params, &mut cache),
            cxt_third_bs_v230318(engine, &params, &mut cache),
        ]
        .into_iter()
        .flatten()
        {
            let value = signal.value();
            let Some(kind) = ["一买", "二买", "三买", "一卖", "二卖", "三卖"]
                .into_iter()
                .find(|k| Some(*k) == value.split('_').next())
            else {
                continue;
            };
            out.push(Signal {
                point: (bi.end_dt().timestamp_millis(), bi.fx_b.fx),
                kind: kind.to_string(),
                buy: kind.ends_with('买'),
            });
        }
    }
    out
}

pub(super) fn analyze(bars: &[Candle], engine: CZSC) -> Analysis {
    let bis = &engine.bi_list;
    let finished = engine.get_finished_bis();
    let provisional = finished.len() < bis.len();
    let p: Vec<_> = bis
        .first()
        .map(|b| &b.fx_a)
        .into_iter()
        .chain(bis.iter().map(|b| &b.fx_b))
        .map(|fx| Pivot {
            i: bars
                .binary_search_by_key(&fx.dt.timestamp_millis(), |b| b.timestamp)
                .expect("CZSC fractal must reference input"),
            price: fx.fx,
            top: fx.mark == Mark::G,
        })
        .collect();
    let pivots = p.iter().map(|v| (bars[v.i].timestamp, v.price)).collect();
    let mut zones = vec![];
    let mut latest = None;
    // Match upstream CZSC.zs_list. An unfinished stroke may be drawn but cannot form a zone.
    for zs in get_zs_seq(&finished) {
        if zs.bis.len() < 3 || !zs.is_valid() || zs.zg <= zs.zd {
            continue;
        }
        let Ok(start) = bis.binary_search_by_key(&zs.sdt, |b| b.start_dt()) else {
            continue;
        };
        zones.push((
            (zs.sdt.timestamp_millis(), zs.zd),
            (zs.edt.timestamp_millis(), zs.zg),
        ));
        latest = Some(Zone {
            start,
            low: zs.zd,
            high: zs.zg,
        });
    }
    let signals = signals(&engine);
    let closes: Vec<_> = bars.iter().map(|b| b.close).collect();
    let h = calc_macd(&closes, 12, 26, 9).macd;
    let alert = alert(bars, &p, latest.as_ref(), &h, &signals);
    Analysis {
        pivots,
        zones,
        signals,
        alert,
        provisional,
    }
}

fn divergence(h: &[f64], a: Pivot, b: Pivot, c: Pivot, d: Pivot, ratio: f64) -> bool {
    let force = |x: Pivot, y: Pivot| {
        let delta = y.price - x.price;
        let area = h[x.i..=y.i]
            .iter()
            .filter(|&&v| if delta >= 0. { v > 0. } else { v < 0. })
            .map(|v| v.abs())
            .sum::<f64>();
        (delta.abs(), area)
    };
    let (amp, area) = force(a, b);
    let (leaving, power) = force(c, d);
    leaving < amp * ratio || power < area * ratio
}
pub(super) fn build_alert(
    bars: &[Candle],
    p: &[Pivot],
    z: Option<&Zone>,
    h: &[f64],
    s: &[Signal],
) -> Option<Alert> {
    alert(bars, p, z, h, s)
}

fn alert(bars: &[Candle], p: &[Pivot], z: Option<&Zone>, h: &[f64], s: &[Signal]) -> Option<Alert> {
    let b = bars.last()?;
    let price = b.close;
    let &last = p.last()?;
    let message = |tag, tone, message| Some(Alert { tag, tone, message });
    if let Some(zone) = z {
        let (lo, hi) = (zone.low, zone.high);
        let band = (hi - lo).max(price * 0.01);
        if last.top
            && last.price > hi
            && price <= last.price
            && price >= hi * 0.992
            && (price <= hi * 1.035 || b.low <= hi + band * 0.25)
        {
            return message(
                "潜在三买",
                "buy",
                format!("现价 {price:.3} 回踩中枢上沿 ZG {hi:.3} 附近"),
            );
        }
        if !last.top
            && last.price < lo
            && price >= last.price
            && price <= lo * 1.008
            && (price >= lo * 0.965 || b.high >= lo - band * 0.25)
        {
            return message(
                "潜在三卖",
                "sell",
                format!("现价 {price:.3} 反抽中枢下沿 ZD {lo:.3} 附近"),
            );
        }
        let entry = zone.start.max(1);
        let from = if last.i >= bars.len().saturating_sub(3) {
            p[p.len() - 2]
        } else {
            last
        };
        let to = Pivot {
            i: bars.len() - 1,
            price,
            top: price >= from.price,
        };
        if divergence(h, p[entry - 1], p[entry], from, to, 0.90) {
            if price < lo && !to.top && !p[entry].top {
                return message(
                    "潜在一买",
                    "buy",
                    format!("现价 {price:.3} 跌破 ZD {lo:.3}，下跌力度背驰"),
                );
            }
            if price > hi && to.top && p[entry].top {
                return message(
                    "潜在一卖",
                    "sell",
                    format!("现价 {price:.3} 突破 ZG {hi:.3}，上涨力度背驰"),
                );
            }
        }
    }
    if let Some(sig) = s.last()
        && sig.point.0 >= bars[bars.len().saturating_sub(46)].timestamp
    {
        let level = sig.point.1;
        if sig.kind == "一买" && price > level && price <= level * 1.08 && last.top {
            return message(
                "潜在二买",
                "buy",
                format!("现价 {price:.3} 回踩未破一买低点 {level:.3}"),
            );
        }
        if sig.kind == "一卖" && price < level && price >= level * 0.92 && !last.top {
            return message(
                "潜在二卖",
                "sell",
                format!("现价 {price:.3} 反弹未破一卖高点 {level:.3}"),
            );
        }
    }
    let zone = z?;
    let (lo, hi) = (zone.low, zone.high);
    message(
        if price > hi {
            "中枢上方"
        } else if price < lo {
            "中枢下方"
        } else {
            "中枢震荡"
        },
        "neutral",
        format!("现价 {price:.3} · 下沿 ZD {lo:.3} · 上沿 ZG {hi:.3}"),
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use czsc_core::objects::freq::Freq;
    fn raw(i: usize, low: f64, width: f64) -> RawBar {
        RawBar {
            symbol: "sz000001".into(),
            dt: chrono::DateTime::from_timestamp_millis(i as i64 * 60000).unwrap(),
            freq: Freq::F5,
            id: i as i32,
            low,
            high: low + width,
            open: low,
            close: low + width / 2.,
            vol: 100. + (i % 113) as f64,
            amount: 0.,
        }
    }
    #[test]
    fn strict_acceptance_uses_raw_span_and_price_separation() {
        for (values, width, count) in [
            (vec![3., 1., 4., 7., 5.], 1., 0),
            (vec![3., 1., 4., 4., 4., 7., 5.], 1., 1),
            (vec![3., 1., 2., 4., 6., 7., 5.], 6., 0),
            (vec![3., 1., 4., 7., 5., 8., 6.], 1., 1),
        ] {
            let bars: Vec<_> = values
                .iter()
                .enumerate()
                .map(|(i, &l)| raw(i, l, width))
                .collect();
            assert!(!CZSC::new(bars.clone(), bars.len(), 5).bi_list.is_empty());
            assert_eq!(strict_czsc(&bars).bi_list.len(), count, "{values:?}");
        }
    }
    #[test]
    fn rejected_reversal_cannot_mask_a_new_extreme() {
        for sign in [1., -1.] {
            let bars: Vec<_> = [10., 8., 10., 12., 14., 16., 14., 12., 14., 17., 14.]
                .into_iter()
                .enumerate()
                .map(|(i, v)| raw(i, 30. + sign * v, 1.))
                .collect();
            // The short reversal 5 -> 7 fails strict acceptance. At 9 the
            // original 1 -> 5 is broken, then 10 confirms the extended 1 -> 9.
            assert_eq!(strict_czsc(&bars[..9]).bi_list.len(), 1);
            assert!(strict_czsc(&bars[..10]).bi_list.is_empty());
            let engine = strict_czsc(&bars);
            assert_eq!(engine.bi_list.len(), 1);
            assert_eq!(engine.bi_list[0].start_dt(), bars[1].dt);
            assert_eq!(engine.bi_list[0].end_dt(), bars[9].dt);
        }
    }

    #[test]
    fn provisional_third_stroke_does_not_create_a_zone_or_alert() {
        let raw: Vec<_> = [3., 1., 4., 7., 5., 3., 4., 6., 4., 3., 2.]
            .into_iter()
            .enumerate()
            .map(|(i, v)| raw(i, v, 1.))
            .collect();
        for n in [9, 11] {
            let engine = CZSC::new(raw[..n].to_vec(), n, 5);
            assert_eq!(engine.bi_list.len(), 3);
            let bars: Vec<_> = raw[..n]
                .iter()
                .map(|b| Candle {
                    timestamp: b.dt.timestamp_millis(),
                    open: b.open,
                    high: b.high,
                    low: b.low,
                    close: b.close,
                    volume: b.vol,
                })
                .collect();
            let result = analyze(&bars, engine);
            assert_eq!(result.pivots.len(), 4);
            assert_eq!(result.provisional, n == 9);
            assert_eq!(result.zones.len(), usize::from(n == 11));
            assert_eq!(result.alert.is_some(), n == 11);
        }
    }
    #[test]
    fn six_unconfirmed_alerts_and_expiration() {
        for buy in [true, false] {
            let mirror = |v: f64| if buy { v } else { 50. - v };
            let check = |values: &[f64], close: f64, first: Option<i64>| {
                let price = mirror(close);
                let bars: Vec<_> = (0..60)
                    .map(|i| Candle {
                        timestamp: i,
                        open: price,
                        high: price,
                        low: price,
                        close: price,
                        volume: 1.,
                    })
                    .collect();
                let pivots: Vec<_> = values
                    .iter()
                    .enumerate()
                    .map(|(i, &p)| Pivot {
                        i: i * 5,
                        price: mirror(p),
                        top: if buy {
                            p > values[i.saturating_sub(1)]
                        } else {
                            p < values[i.saturating_sub(1)]
                        },
                    })
                    .collect();
                let zone = Zone {
                    start: 0,
                    low: if buy { 19. } else { 28. },
                    high: if buy { 22. } else { 31. },
                };
                let signals = first.map(|ts| Signal {
                    kind: (if buy { "一买" } else { "一卖" }).into(),
                    point: (ts, mirror(15.)),
                    buy,
                });
                alert(
                    &bars,
                    &pivots,
                    if first.is_some() { None } else { Some(&zone) },
                    &[0.; 60],
                    signals.as_slice(),
                )
                .map(|a| a.tag)
            };
            assert_eq!(
                check(&[30., 18., 22., 19., 21.], 17., None),
                Some(if buy { "潜在一买" } else { "潜在一卖" })
            );
            assert_eq!(
                check(&[30., 15., 19.], 15.5, Some(14)),
                Some(if buy { "潜在二买" } else { "潜在二卖" })
            );
            assert_eq!(check(&[30., 15., 19.], 15.5, Some(13)), None);
            assert_eq!(
                check(&[10., 20., 14., 19., 15., 25.], 22., None),
                Some(if buy { "潜在三买" } else { "潜在三卖" })
            );
        }
    }
    #[test]
    fn historical_labels_match_czsc_prefixes() {
        let mut seed = 15u32;
        let mut price = 100.;
        let mut kinds = std::collections::BTreeSet::new();
        for _ in 0..8 {
            let bars: Vec<_> = (0..640)
                .map(|i| {
                    seed = seed.wrapping_mul(1664525).wrapping_add(1013904223);
                    price += (seed as f64 / u32::MAX as f64 - 0.5) * 4.;
                    raw(i, price, 1.)
                })
                .collect();
            for mut engine in [CZSC::new(bars.clone(), bars.len(), 5), strict_czsc(&bars)] {
                let actual = signals(&engine);
                let all = std::mem::take(&mut engine.bi_list);
                let mut expected = vec![];
                for bi in all {
                    let ts = bi.end_dt().timestamp_millis();
                    engine.bi_list.push(bi);
                    let params = HashMap::new();
                    let view = ParamView::new(&params);
                    let mut cache = TaCache::default();
                    for signal in [
                        cxt_first_buy_v221126(&engine, &view, &mut cache),
                        cxt_first_sell_v221126(&engine, &view, &mut cache),
                        cxt_second_bs_v230320(&engine, &view, &mut cache),
                        cxt_third_bs_v230318(&engine, &view, &mut cache),
                    ]
                    .into_iter()
                    .flatten()
                    {
                        let label = signal.value().split('_').next().unwrap().to_owned();
                        if label != "其他" {
                            kinds.insert(label.clone());
                            expected.push((ts, label))
                        }
                    }
                }
                assert_eq!(
                    actual
                        .iter()
                        .map(|s| (s.point.0, s.kind.to_owned()))
                        .collect::<Vec<_>>(),
                    expected
                );
            }
        }
        assert_eq!(kinds.len(), 6, "{kinds:?}");
    }
}
