{{ config(materialized='view') }}

WITH source_data AS (
    SELECT * FROM {{ source('raw', 'nyc_yellow_taxi') }}
)

SELECT
    -- 1. Přejmenování identifikátorů (CamelCase -> snake_case)
    VendorID                                       AS vendor_id,

    -- 2. Přetypování a extrakce data (odstranění závislosti na prefixu "tpep_")
    toDate(tpep_pickup_datetime)                   AS datum_jizdy,
    toDateTime(tpep_pickup_datetime)               AS pickup_cas,
    toDateTime(tpep_dropoff_datetime)              AS dropoff_cas,

    -- 3. Řádkový výpočet 1:1 (každý navazující model dostane dobu jízdy stejně)
    dateDiff('minute',
             toDateTime(tpep_pickup_datetime),
             toDateTime(tpep_dropoff_datetime))    AS doba_jizdy_min,

    -- 4. Cizí klíče (stále jen ID, NEpřipojujeme názvy zón přes JOIN!)
    PULocationID                                   AS pickup_location_id,
    DOLocationID                                   AS dropoff_location_id,

    -- 5. Ošetření chybějících hodnot (NULL pasažérů -> výchozí 1)
    coalesce(passenger_count, 1)                   AS pocet_pasazeru,
    trip_distance                                  AS vzdalenost_mil,
    payment_type                                   AS platebni_metoda_kod,

    -- 6. Dekódování číselníku v rámci 1 řádku (bez nutnosti JOINu)
    CASE payment_type
        WHEN 1 THEN 'Karta'
        WHEN 2 THEN 'Hotovost'
        WHEN 3 THEN 'Bez poplatku'
        WHEN 4 THEN 'Spor'
        ELSE 'Jiné'
    END                                            AS platebni_metoda_nazev,

    -- 7. Finanční sloupce + znovupoužitelné makro s ochranou proti dělení nulou
    fare_amount                                    AS sazba_usd,
    tip_amount                                     AS dysko_usd,
    {{ safe_divide('tip_amount * 100', 'fare_amount') }} AS dysko_procent,
    total_amount                                   AS celkem_usd

FROM source_data

-- 8. Jediné místo pravdy pro datovou čistotu (odfiltruje pasti z auditu)
WHERE PULocationID > 0                             -- vyřazení neznámé zóny 0
  AND DOLocationID > 0                             -- vyřazení neznámé výstupní zóny 0
  AND total_amount > 0                             -- vyřazení storen (-20 USD) a nul
  AND trip_distance > 0                            -- vyřazení jízd s 0 ujetými mílemi
  AND fare_amount > 0                              -- ochrana základní sazby
  AND tpep_dropoff_datetime > tpep_pickup_datetime -- vyřazení záporné doby trvání
