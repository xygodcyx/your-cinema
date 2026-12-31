#!/usr/bin/env python3
"""
从豆瓣官方公开接口拉取真实权威榜单数据，生成 assets/data/curated_charts.json。
所有影片元数据（豆瓣 ID、标题、评分、年份、地区、类型、导演、主演、封面、短评）
均直接来源于豆瓣真实接口返回，无任何虚构或随机生成数据。
"""

import json
import os
import re
import ssl
import sys
import time
import urllib.parse
import urllib.request
from concurrent.futures import ThreadPoolExecutor

CTX = ssl.create_default_context()
HEADERS_M = {
    "User-Agent": (
        "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) "
        "AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148"
    ),
    "Referer": "https://m.douban.com/movie/",
}
HEADERS_WEB = {
    "User-Agent": (
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
        "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"
    ),
    "Referer": "https://movie.douban.com/",
}


def fetch_json(url: str, mobile: bool = True, retries: int = 2):
    headers = HEADERS_M if mobile else HEADERS_WEB
    for attempt in range(retries + 1):
        try:
            req = urllib.request.Request(url, headers=headers)
            with urllib.request.urlopen(req, timeout=12, context=CTX) as resp:
                return json.loads(resp.read().decode("utf-8"))
        except Exception as e:
            if attempt == retries:
                print(f"[WARN] fetch failed {url}: {e}", file=sys.stderr)
                return None
            time.sleep(0.5 * (attempt + 1))
    return None


def parse_card_subtitle(sub: str):
    """解析豆瓣 card_subtitle，例如:
    '1994 / 美国 / 剧情 犯罪 / 弗兰克·德拉邦特 / 蒂姆·罗宾斯 摩根·弗里曼'
    """
    parts = [p.strip() for p in (sub or "").split("/") if p.strip()]
    year = ""
    region = ""
    genres = ""
    director = ""
    actors = ""

    idx = 0
    if idx < len(parts) and re.match(r"^\d{4}", parts[idx]):
        year = re.match(r"^(\d{4})", parts[idx]).group(1)
        idx += 1
    if idx < len(parts):
        region = parts[idx]
        idx += 1
    if idx < len(parts):
        genres = parts[idx]
        idx += 1
    if idx < len(parts):
        director = parts[idx]
        idx += 1
    if idx < len(parts):
        actors = " / ".join(parts[idx:])

    return year, region, genres, director, actors


def normalize_rexxar_item(item: dict) -> dict | None:
    title = (item.get("title") or "").strip()
    if not title:
        return None
    douban_id = str(item.get("id") or "").strip()
    rating_obj = item.get("rating") or {}
    val = rating_obj.get("value")
    score = f"{float(val):.1f}" if isinstance(val, (int, float)) and val > 0 else ""

    pic_obj = item.get("pic") or item.get("cover") or {}
    cover_url = ""
    if isinstance(pic_obj, dict):
        cover_url = pic_obj.get("normal") or pic_obj.get("large") or pic_obj.get("url") or ""
    elif isinstance(pic_obj, str):
        cover_url = pic_obj

    year, region, genres, director, actors = parse_card_subtitle(
        item.get("card_subtitle") or item.get("info") or ""
    )
    if not year and item.get("year"):
        year = str(item.get("year"))

    release_date = ""
    pubdate = item.get("pubdate")
    if isinstance(pubdate, list) and pubdate:
        release_date = str(pubdate[0])
    elif isinstance(item.get("release_date"), str):
        release_date = item.get("release_date")

    if not director and isinstance(item.get("directors"), list):
        director = " ".join(
            d.get("name", "") if isinstance(d, dict) else str(d)
            for d in item["directors"][:3]
        ).strip()
    if not actors and isinstance(item.get("actors"), list):
        actors = " ".join(
            a.get("name", "") if isinstance(a, dict) else str(a)
            for a in item["actors"][:5]
        ).strip()
    if not genres and isinstance(item.get("genres"), list):
        genres = " ".join(str(g) for g in item["genres"])
    if not region and isinstance(item.get("countries"), list):
        region = " ".join(str(c) for c in item["countries"])

    raw_desc = item.get("description")
    raw_comment = item.get("comment")
    if isinstance(raw_desc, str) and raw_desc.strip():
        quote = raw_desc.strip()
    elif isinstance(raw_comment, str) and raw_comment.strip():
        quote = raw_comment.strip()
    elif isinstance(raw_comment, dict):
        quote = str(raw_comment.get("comment") or "").strip()
    else:
        quote = ""
    if len(quote) > 80:
        quote = quote[:80].rstrip() + "…"

    media_type = "tv" if item.get("type") == "tv" else "movie"

    return {
        "doubanId": douban_id,
        "title": title,
        "coverUrl": cover_url,
        "score": score,
        "year": year,
        "releaseDate": release_date,
        "region": region,
        "genres": genres,
        "director": director,
        "actors": actors,
        "quote": quote,
        "mediaType": media_type,
    }


def fetch_rexxar_collection(collection_id: str, max_items: int = 50) -> list[dict]:
    items = []
    start = 0
    while start < max_items:
        count = min(50, max_items - start)
        url = (
            f"https://m.douban.com/rexxar/api/v2/subject_collection/"
            f"{collection_id}/items?start={start}&count={count}"
        )
        data = fetch_json(url, mobile=True)
        if not data:
            break
        batch = data.get("subject_collection_items") or []
        if not batch:
            break
        for raw in batch:
            parsed = normalize_rexxar_item(raw)
            if parsed:
                items.append(parsed)
        total = data.get("total") or 0
        start += len(batch)
        if start >= total or len(batch) < count:
            break
        time.sleep(0.15)
    return items


def fetch_rexxar_recommend(
    tag: str,
    sort: str = "U",
    score_range: str | None = None,
    max_items: int = 45,
) -> list[dict]:
    items = []
    start = 0
    while start < max_items:
        count = min(50, max_items - start)
        params = {
            "refresh": 0,
            "start": start,
            "count": count,
            "selected_categories": "{}",
            "uncollect": "false",
            "tags": tag,
            "sort": sort,
        }
        if score_range:
            params["score_range"] = score_range
        url = (
            "https://m.douban.com/rexxar/api/v2/movie/recommend?"
            + urllib.parse.urlencode(params)
        )
        data = fetch_json(url, mobile=True)
        if not data:
            break
        batch = data.get("items") or []
        if not batch:
            break
        for raw in batch:
            if not isinstance(raw, dict):
                continue
            item_type = raw.get("type")
            if item_type and item_type not in ("movie", "tv"):
                continue
            parsed = normalize_rexxar_item(raw)
            if parsed:
                items.append(parsed)
        total = data.get("total") or 0
        start += len(batch)
        if start >= total or len(batch) < count:
            break
        time.sleep(0.2)
    return items


def fetch_douban_subject(subject_id: str) -> dict | None:
    url = f"https://m.douban.com/rexxar/api/v2/movie/{subject_id}"
    raw = fetch_json(url, mobile=True)
    if not raw or not raw.get("title"):
        return None
    item = normalize_rexxar_item(raw)
    if item and not item["quote"]:
        intro = (raw.get("intro") or "").strip().replace("\n", " ")
        if len(intro) > 80:
            intro = intro[:80].rstrip() + "…"
        item["quote"] = intro
    return item


def merge_dedup(lists: list[list[dict]], limit: int) -> list[dict]:
    seen_ids = set()
    seen_titles = set()
    merged = []
    for lst in lists:
        for item in lst:
            did = item.get("doubanId", "")
            t = item.get("title", "")
            if (did and did in seen_ids) or t in seen_titles:
                continue
            if did:
                seen_ids.add(did)
            seen_titles.add(t)
            merged.append(item)
            if len(merged) >= limit:
                break
        if len(merged) >= limit:
            break
    for idx, item in enumerate(merged, start=1):
        item["rank"] = idx
    return merged


# 公认影史哲思电影片单（备用豆瓣条目 ID，优先通过豆瓣官方标签推荐实时拉取）
PHILOSOPHY_SUBJECT_IDS = [
    "1292064",  # 楚门的世界
    "1291843",  # 黑客帝国
    "1292226",  # 2001太空漫游
    "1292434",  # 一一
    "1291548",  # 死亡诗社
    "3541415",  # 盗梦空间
    "1889243",  # 星际穿越
    "1292000",  # 搏击俱乐部
    "1293182",  # 十二怒汉
    "1929463",  # 少年派的奇幻漂流
    "5322596",  # 超脱
    "1292217",  # 穆赫兰道
    "1295656",  # 潜行者
    "1293234",  # 第七封印
    "1293071",  # 野草莓
    "1291839",  # 银翼杀手
    "10512661", # 银翼杀手2049
    "21324900", # 降临
    "1291936",  # 攻壳机动队
    "1292233",  # 发条橙
    "1865703",  # 红辣椒
    "6722879",  # 她
    "4160540",  # 机械姬
    "20438962", # 鸟人
    "27010768", # 寄生虫
    "26842702", # 燃烧
    "30314848", # 瞬息全宇宙
    "1300977",  # 飞向太空
    "2028645",  # 生命之树
    "1291581",  # 春夏秋冬又一春
]

CHART_SPECS = [
    # 排行榜（核心必看与实时热榜）
    ("douban_top250", ["movie_top250"], 250),
    ("hot_movie", ["movie_real_time_hotest", "movie_hot_gaia"], 40),
    ("hot_tv", ["tv_real_time_hotest", "tv_hot"], 40),
    ("weekly_movie", ["movie_weekly_best"], 10),
    ("chinese_tv_weekly", ["tv_chinese_best_weekly", "ECT45KVZI"], 30),
    ("movie_showing", ["movie_showing"], 30),
    # 海外榜
    ("global_tv_weekly", ["tv_global_best_weekly", "ECFA5DI7Q"], 30),
    ("classic_us_tv", ["ECVACWVGI"], 20),
    ("classic_uk_tv", ["ECVACXBWI"], 20),
    ("classic_jp_tv", ["ECBQCUATA"], 20),
    ("classic_kr_tv", ["EC6EC5GBQ"], 20),
    ("hot_jp_kr_tv", ["ECNA46YBA", "ECBE5CBEI"], 30),
    # 风格与场景必看片单（全部取自豆瓣官方对应榜单）
    ("couple_must", ["movie_love", "ECAIPK3MQ", "ECKEPQBWI"], 45),
    ("family_kids", ["ECREPDSVY", "ECXMPOQAI", "film_genre_42", "film_genre_41"], 50),
    ("personal_growth", ["ECF4PIJTI", "ECCEPGM4Y", "film_genre_43"], 45),
    ("top_documentary", ["film_genre_35", "tv_documentary"], 40),
    ("indie_niche", ["ECRAPICRI", "ECLYOFOKA", "EC2IOENJA", "ECK4OEBJY", "ECY4ODRSY", "ECN4POL4I"], 60),
    ("horror", ["film_genre_34", "ECOQPPT4A", "EC6EPQIKA", "ECTMOHSQY"], 50),
    ("comedy", ["movie_comedy", "ECAYN54KI"], 35),
    ("suspense_twist", ["film_genre_32", "ECRUPOGSI"], 35),
    ("mind_bending", ["ECWAPP7MQ"], 20),
    ("scifi", ["movie_scifi", "ECCIPMURQ"], 35),
    ("crime_noir", ["film_genre_46", "ECZ4PG5QI"], 35),
    ("thriller_revenge", ["film_genre_33", "ECQAPKOQI"], 35),
    ("action_wuxia", ["movie_action", "film_genre_50"], 35),
    ("animation", ["film_genre_31", "ECXMPOQAI", "ECREPDSVY", "tv_animation"], 50),
    ("war_history", ["film_genre_45", "ECCYPOAMI", "ECFIPFGXY"], 45),
    ("fantasy_adventure", ["film_genre_48", "film_genre_49"], 35),
    ("music_musical", ["film_genre_39", "film_genre_40", "ECFYPG2SY"], 45),
    ("disaster", ["natural_disasters"], 20),
    ("western", ["film_genre_47"], 20),
    ("hidden_gem_tv", ["ECGI5HUQI", "ECRI46YZQ", "ECEA5DW5Q", "ECZY5IDOY"], 50),
]


def main():
    # 先并发去重拉取所有涉及的豆瓣官方 subject_collection
    needed_collections = {}
    for _, col_ids, limit in CHART_SPECS:
        for cid in col_ids:
            needed_collections[cid] = max(needed_collections.get(cid, 0), 250 if cid == "movie_top250" else min(limit, 50))

    print(f"Fetching {len(needed_collections)} official Douban collections...")
    collection_cache: dict[str, list[dict]] = {}

    def worker(pair):
        cid, lim = pair
        data = fetch_rexxar_collection(cid, max_items=lim)
        return cid, data

    with ThreadPoolExecutor(max_workers=6) as ex:
        for cid, data in ex.map(worker, needed_collections.items()):
            collection_cache[cid] = data
            print(f"  [{cid}] -> {len(data)} items")

    charts: dict[str, list[dict]] = {}
    for key, col_ids, limit in CHART_SPECS:
        merged = merge_dedup([collection_cache.get(cid, []) for cid in col_ids], limit)
        charts[key] = merged
        print(f"Chart {key:20s}: {len(merged)} items")

    # 拉取豆瓣高分哲思电影片单（与客户端实时推荐接口保持一致，失败时回退条目拉取）
    print("Fetching philosophy movies from Douban recommend API...")
    phil_raw = fetch_rexxar_recommend(
        tag="哲学",
        sort="U",
        score_range="8,10",
        max_items=45,
    )
    if len(phil_raw) < 20:
        with ThreadPoolExecutor(max_workers=3) as ex:
            phil_raw.extend(
                x for x in ex.map(fetch_douban_subject, PHILOSOPHY_SUBJECT_IDS) if x
            )
    charts["philosophy"] = merge_dedup([phil_raw], 45)
    print(f"Chart {'philosophy':20s}: {len(charts['philosophy'])} items")

    out_path = os.path.join(
        os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
        "assets",
        "data",
        "curated_charts.json",
    )
    os.makedirs(os.path.dirname(out_path), exist_ok=True)
    payload = {
        "generatedAt": int(time.time() * 1000),
        "source": "Douban Official Charts & Recognized Lists",
        "charts": charts,
    }
    with open(out_path, "w", encoding="utf-8") as f:
        json.dump(payload, f, ensure_ascii=False, separators=(",", ":"))

    total_items = sum(len(v) for v in charts.values())
    size_kb = os.path.getsize(out_path) / 1024
    print(f"\nWrote {out_path}: {len(charts)} charts, {total_items} real items ({size_kb:.1f} KB)")


if __name__ == "__main__":
    main()
