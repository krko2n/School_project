-- Capstone projekt - Část 1: surová vrstva
-- Řešitel: Matěj Fenyko | ClickHouse login: fenyko_matej
-- Dataset: Beer Reviews (https://huggingface.co/datasets/SWilliams20/Kaggle_Beer_Reviews)

-- ============================================================================
-- 1. DDL (DATABASE + TABLES)
-- ============================================================================

CREATE DATABASE IF NOT EXISTS fenyko_matej_capstone_raw;

-- 1 řádek = 1 recenze jednoho piva od jednoho uživatele
CREATE TABLE IF NOT EXISTS fenyko_matej_capstone_raw.beer_reviews
(
    brewery_id         UInt16,
    brewery_name       LowCardinality(String),
    review_time        DateTime('UTC'),
    review_overall     Decimal(2, 1),
    review_aroma       Decimal(2, 1),
    review_appearance  Decimal(2, 1),
    review_profilename String,
    beer_style         LowCardinality(String),
    review_palate      Decimal(2, 1),
    review_taste       Decimal(2, 1),
    beer_name          String,
    beer_abv           Nullable(Decimal(4, 2)),   -- NULL = obsah alkoholu neznáme (není to 0 %)
    beer_beerid        UInt32
)
ENGINE = MergeTree()
ORDER BY (beer_style, review_time);

-- ============================================================================
-- 2. IMPORT DAT (INGESTION)
-- ============================================================================

-- Průzkum souboru před importem
DESCRIBE TABLE s3(capstone_s3, url='http://s3-garage-local.storage.svc.cluster.local:3900/capstone-uploads/fenyko_matej/beer_reviews.csv.gz', format='CSVWithNames');

SELECT * FROM s3(capstone_s3, url='http://s3-garage-local.storage.svc.cluster.local:3900/capstone-uploads/fenyko_matej/beer_reviews.csv.gz', format='CSVWithNames') LIMIT 10;

-- Vyprázdnění tabulky, aby opakovaný import nevytvořil duplicity
TRUNCATE TABLE fenyko_matej_capstone_raw.beer_reviews;

-- Celý dataset v jedné dávce (1 586 614 řádků), bez LIMIT
INSERT INTO fenyko_matej_capstone_raw.beer_reviews
SELECT
    toUInt16(brewery_id)                              AS brewery_id,
    coalesce(nullIf(brewery_name, ''), 'Neznámý')     AS brewery_name,
    toDateTime(review_time, 'UTC')                    AS review_time,
    toDecimal32(review_overall, 1)                    AS review_overall,
    toDecimal32(review_aroma, 1)                      AS review_aroma,
    toDecimal32(review_appearance, 1)                 AS review_appearance,
    coalesce(nullIf(review_profilename, ''), 'Neznámý') AS review_profilename,
    beer_style,
    toDecimal32(review_palate, 1)                     AS review_palate,
    toDecimal32(review_taste, 1)                      AS review_taste,
    beer_name,
    toDecimal32(toString(beer_abv), 2)                AS beer_abv,
    toUInt32(beer_beerid)                             AS beer_beerid
FROM s3(capstone_s3, url='http://s3-garage-local.storage.svc.cluster.local:3900/capstone-uploads/fenyko_matej/beer_reviews.csv.gz', format='CSVWithNames');

-- ============================================================================
-- 3. KONTROLA IMPORTU
-- ============================================================================

-- Počet řádků, rozsah času a kontrolní součet hlavní metriky
SELECT
    count()                       AS pocet_radku,
    min(review_time)              AS prvni_recenze,
    max(review_time)              AS posledni_recenze,
    round(sum(review_overall), 2) AS soucet_review_overall
FROM fenyko_matej_capstone_raw.beer_reviews;

-- Kontrola duplicit: počet úplně shodných řádků navíc (má být 0)
SELECT
    (SELECT count() FROM fenyko_matej_capstone_raw.beer_reviews)
    - (SELECT count() FROM (SELECT DISTINCT * FROM fenyko_matej_capstone_raw.beer_reviews)) AS duplicitni_radky;

-- Kontrola chybějících hodnot
SELECT
    countIf(brewery_name = 'Neznámý')       AS bez_pivovaru,
    countIf(review_profilename = 'Neznámý') AS bez_uzivatele,
    countIf(beer_abv IS NULL)               AS bez_alkoholu
FROM fenyko_matej_capstone_raw.beer_reviews;

-- Náhled dat
SELECT * FROM fenyko_matej_capstone_raw.beer_reviews LIMIT 5;

-- ============================================================================
-- 4. ANALYTICKE SQL (WINDOW FUNKCE)
-- ============================================================================

-- Dotaz 1 (Top N ve skupině): Která 3 piva mají v každém pivním stylu nejlepší průměrné hodnocení, pokud mají aspoň 100 recenzí?
WITH piva AS (
    SELECT
        beer_style,
        beer_beerid,
        any(beer_name)                AS pivo,
        any(brewery_name)             AS pivovar,
        count()                       AS pocet_recenzi,
        round(avg(review_overall), 3) AS prumerne_hodnoceni
    FROM fenyko_matej_capstone_raw.beer_reviews
    GROUP BY beer_style, beer_beerid
    HAVING count() >= 100
),
poradi AS (
    SELECT
        *,
        ROW_NUMBER() OVER (
            PARTITION BY beer_style
            ORDER BY prumerne_hodnoceni DESC, pocet_recenzi DESC, beer_beerid
        ) AS poradi_ve_stylu
    FROM piva
)
SELECT beer_style, poradi_ve_stylu, pivo, pivovar, pocet_recenzi, prumerne_hodnoceni
FROM poradi
WHERE poradi_ve_stylu <= 3
ORDER BY beer_style, poradi_ve_stylu;

-- Dotaz 2 (meziobdobní vývoj): O kolik se meziročně změnil počet recenzí v celých letech 2002-2011?
WITH roky AS (
    SELECT
        toYear(review_time) AS rok,
        count()             AS pocet_recenzi
    FROM fenyko_matej_capstone_raw.beer_reviews
    WHERE review_time >= '2002-01-01 00:00:00' AND review_time < '2012-01-01 00:00:00'
    GROUP BY rok
),
srovnani AS (
    SELECT
        rok,
        pocet_recenzi,
        LAG(toNullable(pocet_recenzi), 1) OVER (ORDER BY rok) AS predchozi_rok
    FROM roky
)
SELECT
    rok,
    pocet_recenzi,
    predchozi_rok,
    toInt64(pocet_recenzi) - toInt64(predchozi_rok)                  AS rozdil,
    round((pocet_recenzi - predchozi_rok) * 100 / predchozi_rok, 2)  AS zmena_procent
FROM srovnani
WHERE predchozi_rok IS NOT NULL
ORDER BY rok;

-- Dotaz 3 (okenní rámec): Jak od ledna 2002 do prosince 2011 narůstal celkový počet recenzí a jaký byl jejich tříměsíční klouzavý průměr?
WITH mesice AS (
    SELECT
        toStartOfMonth(review_time) AS mesic,
        count()                     AS pocet_recenzi
    FROM fenyko_matej_capstone_raw.beer_reviews
    WHERE review_time >= '2002-01-01 00:00:00' AND review_time < '2012-01-01 00:00:00'
    GROUP BY mesic
)
SELECT
    mesic,
    pocet_recenzi,
    sum(pocet_recenzi) OVER (
        ORDER BY mesic
        ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
    ) AS kumulativni_pocet,
    round(avg(pocet_recenzi) OVER (
        ORDER BY mesic
        ROWS BETWEEN 2 PRECEDING AND CURRENT ROW
    ), 2) AS klouzavy_prumer_3m
FROM mesice
ORDER BY mesic;
