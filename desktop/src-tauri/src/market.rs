use chrono::{NaiveDate, NaiveDateTime, TimeDelta};
use czsc_core::{
    analyze::CZSC,
    objects::{bar::RawBar, freq::Freq},
};
use serde::Serialize;
use serde_json::Value;
use std::time::Duration;

#[derive(Serialize)]
struct Candle {
    timestamp: i64,
    open: f64,
    high: f64,
    low: f64,
    close: f64,
    volume: f64,
}
type Point = (i64, f64);
#[derive(Serialize)]
pub struct Series {
    name: String,
    bars: Vec<Candle>,
    pivots: Vec<Point>,
    zones: Vec<(Point, Point)>,
    adjusted: bool,
    provisional: bool,
}

fn frequency(period: &str) -> Result<Freq, String> {
    match period {
        "day" => Ok(Freq::D),
        "week" => Ok(Freq::W),
        "month" => Ok(Freq::M),
        "m5" => Ok(Freq::F5),
        "m30" => Ok(Freq::F30),
        "m60" => Ok(Freq::F60),
        _ => Err("不支持的周期".into()),
    }
}

fn endpoint(code: &str, period: &str) -> Result<String, String> {
    frequency(period)?;
    let hk = code.starts_with("hk");
    if !(hk || ["sh", "sz", "bj"].iter().any(|m| code.starts_with(m)))
        || code.len() != if hk { 7 } else { 8 }
        || !code[2..].bytes().all(|b| b.is_ascii_digit())
    {
        return Err("股票代码格式错误".into());
    }
    if let Some(minutes) = period.strip_prefix('m').filter(|_| period != "month") {
        if hk {
            return Ok(format!(
                "https://push2his.eastmoney.com/api/qt/stock/kline/get?secid=116.{}&fields1=f1,f2,f3,f4,f5,f6&fields2=f51,f52,f53,f54,f55,f56,f57,f58,f59,f60,f61&klt={minutes}&fqt=1&end=20500101&lmt=320",
                &code[2..]
            ));
        }
        return Ok(format!(
            "https://ifzq.gtimg.cn/appstock/app/kline/mkline?param={code},{period},,320"
        ));
    }
    let route = if hk { "hkfqkline" } else { "fqkline" };
    Ok(format!(
        "https://web.ifzq.gtimg.cn/appstock/app/{route}/get?param={code},{period},,,640,qfq"
    ))
}

fn parse_row(row: &[Value]) -> Option<Candle> {
    let date = row.first()?.as_str()?;
    let dt = match date.len() {
        10 => NaiveDate::parse_from_str(date, "%Y-%m-%d")
            .ok()?
            .and_hms_opt(0, 0, 0)?,
        12 => NaiveDateTime::parse_from_str(date, "%Y%m%d%H%M").ok()?,
        _ => NaiveDateTime::parse_from_str(date, "%Y-%m-%d %H:%M").ok()?,
    };
    let num = |i: usize| {
        let v = row.get(i)?;
        v.as_f64()
            .or_else(|| v.as_str()?.parse().ok())
            .filter(|n| n.is_finite())
    };
    let (open, close, high, low) = (num(1)?, num(2)?, num(3)?, num(4)?);
    if high < open.max(close) || low > open.min(close) {
        return None;
    }
    Some(Candle {
        timestamp: (dt - TimeDelta::hours(8)).and_utc().timestamp_millis(),
        open,
        close,
        high,
        low,
        volume: num(5).unwrap_or_default(),
    })
}

// Match the Swift three-stroke overlap and extension rule.
fn zones(p: &[Point]) -> Vec<(Point, Point)> {
    let mut out = vec![];
    let mut i = 0;
    while i + 3 < p.len() {
        let (mut lo, mut hi) = (f64::NEG_INFINITY, f64::INFINITY);
        for w in p[i..=i + 3].windows(2) {
            lo = lo.max(w[0].1.min(w[1].1));
            hi = hi.min(w[0].1.max(w[1].1));
        }
        if lo >= hi {
            i += 1;
            continue;
        }
        let mut j = i + 3;
        while j + 1 < p.len() && p[j].1.max(p[j + 1].1) > lo && p[j].1.min(p[j + 1].1) < hi {
            j += 1
        }
        out.push(((p[i].0, lo), (p[j].0, hi)));
        i = j;
    }
    out
}

fn parse(data: &Value, code: &str, period: &str) -> Result<Series, String> {
    let freq = frequency(period)?;
    let root = &data["data"];
    let item = &root[code];
    let mut bars = vec![];
    let mut push = |row: &[Value]| {
        if let Some(b) = parse_row(row)
            && bars
                .last()
                .is_none_or(|prev: &Candle| b.timestamp > prev.timestamp)
        {
            bars.push(b)
        }
    };
    let (name, adjusted) =
        if code.starts_with("hk") && matches!(freq, Freq::F5 | Freq::F30 | Freq::F60) {
            if root["code"] != code[2..] {
                return Err("港股代码不匹配".into());
            }
            for line in root["klines"].as_array().ok_or("未获取到港股分钟行情")? {
                if let Some(s) = line.as_str() {
                    push(&s.split(',').map(Value::from).collect::<Vec<_>>())
                }
            }
            (&root["name"], true)
        } else {
            let qfq = item[format!("qfq{period}")]
                .as_array()
                .filter(|r| !r.is_empty());
            for row in qfq
                .or_else(|| item[period].as_array())
                .ok_or("暂无该股票行情")?
            {
                if let Some(r) = row.as_array() {
                    push(r)
                }
            }
            (&item["qt"][code][1], qfq.is_some())
        };
    if bars.is_empty() {
        return Err("无有效 K 线".into());
    }
    let raw = bars
        .iter()
        .enumerate()
        .map(|(i, b)| RawBar {
            symbol: code.into(),
            dt: chrono::DateTime::from_timestamp_millis(b.timestamp).unwrap(),
            freq,
            id: i as i32,
            open: b.open,
            high: b.high,
            low: b.low,
            close: b.close,
            vol: b.volume,
            amount: 0.,
        })
        .collect();
    let analysis = CZSC::new(raw, bars.len(), 5);
    let provisional = analysis.get_finished_bis().len() < analysis.bi_list.len();
    let mut pivots = vec![];
    for bi in analysis.bi_list {
        if pivots.is_empty() {
            pivots.push((bi.fx_a.dt.timestamp_millis(), bi.fx_a.fx))
        }
        pivots.push((bi.fx_b.dt.timestamp_millis(), bi.fx_b.fx))
    }
    Ok(Series {
        name: name.as_str().unwrap_or(code).into(),
        bars,
        zones: zones(&pivots),
        pivots,
        adjusted,
        provisional,
    })
}

#[tauri::command]
pub async fn series(code: String, period: String) -> Result<Series, String> {
    let url = endpoint(&code, &period)?;
    let data = reqwest::Client::new()
        .get(url)
        .timeout(Duration::from_secs(9))
        .send()
        .await
        .and_then(|r| r.error_for_status())
        .map_err(|_| "行情请求失败，请检查网络")?
        .json()
        .await
        .map_err(|_| "行情格式异常")?;
    parse(&data, &code, &period)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    #[test]
    fn swift_five_bar_fixture() {
        let rows: Vec<_> = [3, 1, 4, 7, 5]
            .into_iter()
            .enumerate()
            .map(|(i, l)| json!([format!("2026-01-0{}", i + 1), l, l, l + 1, l, 50]))
            .collect();
        let s = parse(
            &json!({"data":{"sh600519":{"qfqday":rows}}}),
            "sh600519",
            "day",
        )
        .unwrap();
        assert_eq!(
            s.pivots,
            vec![(s.bars[1].timestamp, 1.), (s.bars[3].timestamp, 8.)]
        );
    }
    #[test]
    fn validates_inputs() {
        assert!(endpoint("sh60051&", "day").is_err());
        assert!(endpoint("sh600519", "m1").is_err());
        assert!(endpoint("hk01357", "month").unwrap().contains("hkfqkline"));
        assert!(parse(&json!({"data":{"sz000001":{"day":[]}}}), "sz000001", "day").is_err());
    }
    #[test]
    fn intraday_sources() {
        let a=parse(&json!({"data":{"bj920001":{"m5":[["202612151110",1,2,3,1,100],["202612151110",1,2,3,1,100]]}}}),"bj920001","m5").unwrap();
        let h = parse(
            &json!({"data":{"code":"01357","klines":["2026-12-15 11:10,1,2,3,1,100"]}}),
            "hk01357",
            "m5",
        )
        .unwrap();
        assert_eq!(a.bars.len(), 1);
        assert_eq!(a.bars[0].timestamp, h.bars[0].timestamp);
        assert_eq!(h.bars[0].volume, 100.);
    }
    #[test]
    fn zone_extension() {
        assert_eq!(
            zones(&[
                (1, 1.),
                (2, 8.),
                (3, 2.),
                (4, 7.),
                (5, 4.),
                (6, 9.),
                (7, 8.)
            ]),
            vec![((1, 2.), (6, 7.))]
        );
    }
    #[test]
    #[ignore = "requires live market endpoints"]
    fn live() {
        tauri::async_runtime::block_on(async {
            let mut failed = vec![];
            for (code, period) in [
                ("sh600519", "day"),
                ("sz000001", "m5"),
                ("hk01357", "week"),
                ("hk01357", "m30"),
            ] {
                match series(code.into(), period.into()).await {
                    Ok(s) => println!(
                        "{code} {period} {} bars {} pivots {} zones",
                        s.bars.len(),
                        s.pivots.len(),
                        s.zones.len()
                    ),
                    Err(e) => failed.push((code, period, e)),
                }
            }
            assert!(failed.is_empty(), "{failed:?}");
        });
    }
}
