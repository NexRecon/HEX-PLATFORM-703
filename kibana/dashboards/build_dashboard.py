"""Build a Kibana saved-objects NDJSON for the TI lab dashboard.

Usage:  python build_dashboard.py <data_view_id> [out.ndjson]
Produces aggregation-based visualizations + one dashboard, referencing the
existing `ti-indicators` data view. Import with the Kibana _import API.
"""
import json
import sys
import os

DATA_VIEW_ID = sys.argv[1] if len(sys.argv) > 1 else "ti-indicators"
OUT = sys.argv[2] if len(sys.argv) > 2 else os.path.join(os.path.dirname(__file__), "ti-lab-dashboard.ndjson")


def viz(vid, title, vis_state, query="", filters=None):
    ss = {"query": {"query": query, "language": "kuery"}, "filter": filters or [],
          "indexRefName": "kibanaSavedObjectMeta.searchSourceJSON.index"}
    return {
        "id": vid,
        "type": "visualization",
        "attributes": {
            "title": title,
            "visState": json.dumps(vis_state),
            "uiStateJSON": "{}",
            "description": "",
            "version": 1,
            "kibanaSavedObjectMeta": {"searchSourceJSON": json.dumps(ss)},
        },
        "references": [{
            "name": "kibanaSavedObjectMeta.searchSourceJSON.index",
            "type": "index-pattern",
            "id": DATA_VIEW_ID,
        }],
    }


def metric_state(title):
    return {"title": title, "type": "metric",
            "aggs": [{"id": "1", "enabled": True, "type": "count", "schema": "metric", "params": {}}],
            "params": {"addTooltip": True, "addLegend": False, "type": "metric",
                       "metric": {"percentageMode": False, "useRanges": False, "colorSchema": "Green to Red",
                                  "metricColorMode": "None", "colorsRange": [{"from": 0, "to": 100000}],
                                  "labels": {"show": True}, "invertColors": False,
                                  "style": {"bgFill": "#000", "bgColor": False, "labelColor": False,
                                            "subText": "", "fontSize": 48}}}}


def pie_state(field, size=10):
    return {"title": field, "type": "pie",
            "aggs": [{"id": "1", "enabled": True, "type": "count", "schema": "metric", "params": {}},
                     {"id": "2", "enabled": True, "type": "terms", "schema": "segment",
                      "params": {"field": field, "size": size, "order": "desc", "orderBy": "1",
                                 "otherBucket": False, "missingBucket": False}}],
            "params": {"type": "pie", "addTooltip": True, "addLegend": True, "legendPosition": "right",
                       "isDonut": True, "labels": {"show": True, "values": True, "last_level": True, "truncate": 100}}}


def _axes(horizontal):
    cat_pos = "left" if horizontal else "bottom"
    val_pos = "bottom" if horizontal else "left"
    return ([{"id": "CategoryAxis-1", "type": "category", "position": cat_pos, "show": True, "style": {},
              "scale": {"type": "linear"}, "labels": {"show": True, "truncate": 100, "filter": not horizontal},
              "title": {}}],
            [{"id": "ValueAxis-1", "name": "LeftAxis-1", "type": "value", "position": val_pos, "show": True,
              "style": {}, "scale": {"type": "linear", "mode": "normal"},
              "labels": {"show": True, "rotate": 0, "filter": False, "truncate": 100}, "title": {"text": "Count"}}])


def _bar_params(horizontal):
    cat, val = _axes(horizontal)
    return {"type": "histogram", "grid": {"categoryLines": False}, "categoryAxes": cat, "valueAxes": val,
            "seriesParams": [{"show": True, "type": "histogram", "mode": "normal",
                              "data": {"label": "Count", "id": "1"}, "valueAxis": "ValueAxis-1",
                              "drawLinesBetweenPoints": True, "lineWidth": 2, "showCircles": True,
                              "interpolate": "linear"}],
            "addTooltip": True, "addLegend": False, "legendPosition": "right", "times": [],
            "addTimeMarker": False, "labels": {"show": False},
            "thresholdLine": {"show": False, "value": 10, "width": 1, "style": "full", "color": "#E7664C"}}


def bar_state(field, size=10, horizontal=False):
    return {"title": field, "type": "horizontal_bar" if horizontal else "histogram",
            "aggs": [{"id": "1", "enabled": True, "type": "count", "schema": "metric", "params": {}},
                     {"id": "2", "enabled": True, "type": "terms", "schema": "segment",
                      "params": {"field": field, "size": size, "order": "desc", "orderBy": "1",
                                 "otherBucket": False, "missingBucket": False}}],
            "params": _bar_params(horizontal)}


def timeline_state(title, field):
    return {"title": title, "type": "histogram",
            "aggs": [{"id": "1", "enabled": True, "type": "count", "schema": "metric", "params": {}},
                     {"id": "2", "enabled": True, "type": "date_histogram", "schema": "segment",
                      "params": {"field": field, "useNormalizedEsInterval": True, "scaleMetricValues": False,
                                 "interval": "auto", "drop_partials": False, "min_doc_count": 1,
                                 "extended_bounds": {}}}],
            "params": _bar_params(False)}


def table_state(title, field, size=10):
    return {"title": title, "type": "table",
            "aggs": [{"id": "1", "enabled": True, "type": "count", "schema": "metric", "params": {}},
                     {"id": "2", "enabled": True, "type": "terms", "schema": "bucket",
                      "params": {"field": field, "size": size, "order": "desc", "orderBy": "1"}}],
            "params": {"perPage": 10, "showPartialRows": False, "showMetricsAtAllLevels": False,
                       "showTotalRows": True, "showToolbar": True,
                       "sort": {"columnIndex": None, "direction": None}}}


# ---- define visualizations ----
vises = [
    viz("lab-viz-count", "Lab · Total IOCs", metric_state("Total IOCs")),
    viz("lab-viz-type", "Lab · By IOC Type", pie_state("ioc_type")),
    viz("lab-viz-severity", "Lab · By Severity", pie_state("severity")),
    viz("lab-viz-actor", "Lab · Top Threat Actors", bar_state("threat_actor", horizontal=True)),
    viz("lab-viz-mitre", "Lab · MITRE Techniques", bar_state("mitre_technique", size=20)),
    viz("lab-viz-timeline", "Lab · IOCs Over Time", timeline_state("IOCs over time", "first_seen")),
    viz("lab-viz-values", "Lab · Top Indicator Values", table_state("Top values", "value", size=10)),
]

# ---- layout (Kibana grid = 48 wide) ----
layout = [
    ("lab-viz-count", 0, 0, 10, 15),
    ("lab-viz-type", 10, 0, 19, 15),
    ("lab-viz-severity", 29, 0, 19, 15),
    ("lab-viz-actor", 0, 15, 24, 15),
    ("lab-viz-mitre", 24, 15, 24, 15),
    ("lab-viz-timeline", 0, 30, 32, 15),
    ("lab-viz-values", 32, 30, 16, 15),
]

panels, refs = [], []
for i, (vid, x, y, w, h) in enumerate(layout, start=1):
    name = f"panel_{i}"
    panels.append({"version": "8.15.0", "type": "visualization",
                   "gridData": {"x": x, "y": y, "w": w, "h": h, "i": str(i)},
                   "panelIndex": str(i), "embeddableConfig": {"enhancements": {}}, "panelRefName": name})
    refs.append({"name": name, "type": "visualization", "id": vid})

dashboard = {
    "id": "ti-lab-dashboard", "type": "dashboard",
    "attributes": {
        "title": "TI Lab · Threat Indicators",
        "description": "Synthetic threat-intelligence overview (LAB data only).",
        "panelsJSON": json.dumps(panels),
        "optionsJSON": json.dumps({"useMargins": True, "hidePanelTitles": False, "syncColors": False}),
        "timeRestore": True, "timeTo": "now", "timeFrom": "now-30d",
        "refreshInterval": {"pause": True, "value": 0}, "version": 1,
        "kibanaSavedObjectMeta": {"searchSourceJSON": json.dumps({"query": {"query": "", "language": "kuery"},
                                                                  "filter": []})},
    },
    "references": refs,
}

with open(OUT, "w", encoding="utf-8", newline="\n") as f:
    for obj in vises + [dashboard]:
        f.write(json.dumps(obj) + "\n")

print(f"wrote {len(vises)} visualizations + 1 dashboard -> {OUT}")
print(f"data view id used: {DATA_VIEW_ID}")
