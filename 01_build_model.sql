/* =====================================================================
   Logistics Operations Analytics - model build (SQL Server)

   Builds the final analytics layer on top of the 14 source tables, in
   dependency order. Safe to re-run: every object is dropped and recreated.

     1. dim_date and the dimension views
     2. v_trip_facts            the helper: every trip priced once
     3. v_delivery_performance  delay and on-time classes
     4. v_lane_profit           lane x month
     5. v_truck_cost            truck x month (trips with no truck are UNASSIGNED)
     6. v_truck_lifecycle       adds lifetime miles, age and mileage bands
     7. v_driver_month          driver x month (trips with no driver are UNASSIGNED)
     8. v_customer_value        customer x month
     9. v_data_quality          12 reconciliation checks

   After it runs, execute 02_validation_and_diagnostics.sql: every row of
   v_data_quality should say Pass.
   ===================================================================== */


/* =====================================================================
   1. DATE TABLE AND DIMENSIONS
   ===================================================================== */

-- B1. Date table (physical table; weekday numbers are Monday = 1 regardless of server settings)
IF OBJECT_ID('dim_date', 'U') IS NOT NULL
    DROP TABLE dim_date;
GO

CREATE TABLE dim_date (
    date_key         date         NOT NULL PRIMARY KEY,
    year_num         int          NOT NULL,
    quarter_num      int          NOT NULL,
    month_num        int          NOT NULL,
    month_name       nvarchar(3)  NOT NULL,
    month_start      date         NOT NULL,
    year_month       char(7)      NOT NULL,
    day_of_week_num  int          NOT NULL,
    day_name         nvarchar(3)  NOT NULL,
    is_weekend       bit          NOT NULL
);
GO

WITH d AS (
    SELECT CAST('2021-01-01' AS date) AS dt
    UNION ALL
    SELECT DATEADD(DAY, 1, dt) FROM d WHERE dt < '2025-12-31'
),
w AS (
    SELECT dt, (DATEDIFF(DAY, '19000101', dt) % 7) + 1 AS dow   -- 1900-01-01 was a Monday
    FROM d
)
INSERT INTO dim_date (date_key, year_num, quarter_num, month_num, month_name, month_start,
                      year_month, day_of_week_num, day_name, is_weekend)
SELECT dt,
       YEAR(dt),
       DATEPART(QUARTER, dt),
       MONTH(dt),
       CHOOSE(MONTH(dt), 'Jan','Feb','Mar','Apr','May','Jun','Jul','Aug','Sep','Oct','Nov','Dec'),
       DATEFROMPARTS(YEAR(dt), MONTH(dt), 1),
       CONVERT(char(7), dt, 120),
       dow,
       CHOOSE(dow, 'Mon','Tue','Wed','Thu','Fri','Sat','Sun'),
       CASE WHEN dow >= 6 THEN 1 ELSE 0 END
FROM w
OPTION (MAXRECURSION 0);
GO

-- B2. Dimension views (descriptive attributes only; no licence numbers, birth dates, VINs or card numbers)
IF OBJECT_ID('dim_driver', 'V') IS NOT NULL DROP VIEW dim_driver;
GO
CREATE VIEW dim_driver AS
SELECT driver_id,
       first_name + ' ' + last_name AS driver_name,
       hire_date,
       termination_date,
       employment_status,
       cdl_class,
       years_experience,
       home_terminal
FROM drivers;
GO

IF OBJECT_ID('dim_truck', 'V') IS NOT NULL DROP VIEW dim_truck;
GO
CREATE VIEW dim_truck AS
SELECT truck_id,
       unit_number,
       make,
       model_year,
       acquisition_date,
       acquisition_mileage,
       fuel_type,
       tank_capacity_gallons,
       status AS truck_status,
       home_terminal
FROM trucks;
GO

IF OBJECT_ID('dim_customer', 'V') IS NOT NULL DROP VIEW dim_customer;
GO
CREATE VIEW dim_customer AS
SELECT customer_id,
       customer_name,
       customer_type,
       account_status,
       primary_freight_type,
       credit_terms_days,
       contract_start_date,
       annual_revenue_potential
-- customer_label (name plus account id) is added in Power BI as a calculated column
FROM customers;
GO

IF OBJECT_ID('dim_route', 'V') IS NOT NULL DROP VIEW dim_route;
GO
CREATE VIEW dim_route AS
SELECT route_id,
       origin_city,
       origin_state,
       destination_city,
       destination_state,
       origin_city + ' to ' + destination_city AS route_name,
       typical_distance_miles,
       base_rate_per_mile,
       typical_transit_days,
       -- bands are a starting point: adjust after looking at the distance distribution
       CASE WHEN typical_distance_miles < 250  THEN '1. Under 250 mi'
            WHEN typical_distance_miles < 500  THEN '2. 250-499 mi'
            WHEN typical_distance_miles < 1000 THEN '3. 500-999 mi'
            ELSE                                    '4. 1000+ mi' END AS distance_band,
       CASE WHEN typical_distance_miles < 250  THEN 1
            WHEN typical_distance_miles < 500  THEN 2
            WHEN typical_distance_miles < 1000 THEN 3
            ELSE 4 END AS distance_band_sort
FROM routes;
GO

/* =====================================================================
   2. HELPER VIEW: v_trip_facts
   ===================================================================== */

IF OBJECT_ID('v_trip_facts', 'V') IS NOT NULL
    DROP VIEW v_trip_facts;
GO

CREATE VIEW v_trip_facts AS
WITH incident AS (
    SELECT trip_id,
           COUNT(*) AS incidents,
           SUM(ISNULL(vehicle_damage_cost, 0) + ISNULL(cargo_damage_cost, 0)) AS incident_cost
    FROM safety_incidents
    WHERE trip_id IS NOT NULL
    GROUP BY trip_id
),
price_month AS (
    SELECT DATEFROMPARTS(YEAR(purchase_date), MONTH(purchase_date), 1) AS month_start,
           SUM(total_cost) / NULLIF(SUM(gallons), 0) AS price_per_gallon
    FROM fuel_purchases
    GROUP BY DATEFROMPARTS(YEAR(purchase_date), MONTH(purchase_date), 1)
),
price_all AS (
    SELECT SUM(total_cost) / NULLIF(SUM(gallons), 0) AS price_per_gallon
    FROM fuel_purchases
)
SELECT
    t.trip_id,
    t.load_id,
    l.customer_id,
    l.route_id,
    t.driver_id,
    t.truck_id,
    t.trailer_id,
    t.trip_status,
    l.load_type,
    l.booking_type,
    l.load_date,
    DATEFROMPARTS(YEAR(l.load_date), MONTH(l.load_date), 1) AS load_month_start,
    t.dispatch_date,
    DATEFROMPARTS(YEAR(t.dispatch_date), MONTH(t.dispatch_date), 1) AS dispatch_month_start,
    r.origin_city,
    r.destination_city,
    r.origin_city + ' to ' + r.destination_city AS route_name,
    CAST(ISNULL(t.actual_distance_miles, 0) AS int) AS miles,
    CAST(ISNULL(t.fuel_gallons_used, 0) AS float) AS fuel_gallons,
    CAST(t.average_mpg AS float) AS average_mpg,
    CAST(ISNULL(t.idle_time_hours, 0) AS float) AS idle_hours,
    CAST(ISNULL(t.actual_duration_hours, 0) AS float) AS duration_hours,
    CAST(ISNULL(l.revenue, 0) AS float) AS revenue,
    CAST(ISNULL(l.fuel_surcharge, 0) AS float) AS fuel_surcharge,
    CAST(ISNULL(l.accessorial_charges, 0) AS float) AS accessorial_charges,
    CAST(ISNULL(t.fuel_gallons_used, 0) * ISNULL(pm.price_per_gallon, pa.price_per_gallon) AS float) AS fuel_cost,
    ISNULL(i.incidents, 0) AS incidents,
    CAST(ISNULL(i.incident_cost, 0) AS float) AS incident_cost,
    CAST(ISNULL(r.base_rate_per_mile, 0) * ISNULL(t.actual_distance_miles, 0) AS float) AS revenue_ratecard_actual,
    CAST(ISNULL(pm.price_per_gallon, pa.price_per_gallon) AS float) AS fuel_price_per_gallon
FROM trips t
JOIN loads l ON l.load_id = t.load_id
JOIN routes r ON r.route_id = l.route_id
CROSS JOIN price_all pa
LEFT JOIN price_month pm
       ON pm.month_start = DATEFROMPARTS(YEAR(t.dispatch_date), MONTH(t.dispatch_date), 1)
LEFT JOIN incident i ON i.trip_id = t.trip_id;
GO

/* =====================================================================
   3. v_delivery_performance
   ===================================================================== */

IF OBJECT_ID('v_delivery_performance', 'V') IS NOT NULL
    DROP VIEW v_delivery_performance;
GO

CREATE VIEW v_delivery_performance AS
SELECT
    de.event_id,
    de.load_id,
    de.trip_id,
    l.customer_id,
    l.route_id,
    t.driver_id,
    t.truck_id,
    r.origin_city,
    r.destination_city,
    r.origin_city + ' to ' + r.destination_city AS route_name,
    y.s AS scheduled_at,
    y.a AS actual_at,
    CAST(x.ds / 60.0 AS decimal(9,2)) AS delay_minutes,   -- elapsed minutes, from seconds
    CAST(de.on_time_flag AS int) AS on_time_flag,
    de.detention_minutes,
    CAST(y.a AS date) AS delivery_date,
    DATEFROMPARTS(YEAR(CAST(y.a AS date)), MONTH(CAST(y.a AS date)), 1) AS month_start,
    DATENAME(WEEKDAY, CAST(y.a AS date)) AS day_of_week,
    DATEPART(WEEKDAY, CAST(y.a AS date)) AS dow_number,
    -- the source on_time_flag is 1 when the actual time is within 2 hours of the scheduled time
    CASE WHEN y.s IS NULL OR y.a IS NULL     THEN '0. Unknown'
         WHEN y.a < DATEADD(HOUR, -2, y.s)   THEN '1. Early (over 2h)'
         WHEN y.a <= DATEADD(HOUR, 2, y.s)   THEN '2. Within 2h window'
         ELSE                                     '3. Late (over 2h)' END AS delay_class,
    CASE WHEN y.s IS NULL OR y.a IS NULL     THEN 0
         WHEN y.a < DATEADD(HOUR, -2, y.s)   THEN 1
         WHEN y.a <= DATEADD(HOUR, 2, y.s)   THEN 2
         ELSE 3 END AS delay_class_sort,
    CAST(FLOOR(x.ds / 3600.0) AS int) AS delay_hour_bin    -- whole hours from schedule, for the histogram
FROM delivery_events de
JOIN loads l ON l.load_id = de.load_id
JOIN trips t ON t.trip_id = de.trip_id
JOIN routes r ON r.route_id = l.route_id
CROSS APPLY (SELECT TRY_CAST(de.scheduled_datetime AS datetime2) AS s,
                    TRY_CAST(de.actual_datetime    AS datetime2) AS a) y
CROSS APPLY (SELECT DATEDIFF(SECOND, y.s, y.a) AS ds) x
WHERE de.event_type = 'Delivery';
GO

/* =====================================================================
   4. v_lane_profit
   ===================================================================== */

IF OBJECT_ID('v_lane_profit', 'V') IS NOT NULL DROP VIEW v_lane_profit;
GO
CREATE VIEW v_lane_profit AS
SELECT
    route_id,
    route_name,
    origin_city,
    destination_city,
    load_month_start AS month_start,
    SUM(revenue)             AS revenue,
    SUM(fuel_surcharge)      AS fuel_surcharge,
    SUM(accessorial_charges) AS accessorial_charges,
    SUM(fuel_cost)           AS fuel_cost,
    SUM(incident_cost)       AS incident_cost,
    SUM(incidents)           AS incidents,
    SUM(revenue + fuel_surcharge + accessorial_charges - fuel_cost - incident_cost) AS contribution,
    SUM(miles)               AS miles,
    COUNT(DISTINCT load_id)  AS loads,
    SUM(revenue + fuel_surcharge + accessorial_charges - fuel_cost - incident_cost)
        / NULLIF(SUM(CAST(miles AS float)), 0) AS contribution_per_mile
FROM v_trip_facts
GROUP BY route_id, route_name, origin_city, destination_city, load_month_start;
GO

/* =====================================================================
   5. v_truck_cost
   ===================================================================== */

IF OBJECT_ID('v_truck_cost', 'V') IS NOT NULL
    DROP VIEW v_truck_cost;
GO

CREATE VIEW v_truck_cost AS
WITH trip AS (
    SELECT ISNULL(truck_id, 'UNASSIGNED') AS truck_id,
           dispatch_month_start AS month_start,
           COUNT(*) AS trips,
           SUM(miles) AS miles,
           SUM(revenue) AS revenue,
           SUM(fuel_surcharge + accessorial_charges) AS surcharges,
           SUM(fuel_gallons) AS fuel_gallons,
           SUM(fuel_cost) AS fuel_cost,
           SUM(incidents) AS incidents,
           SUM(incident_cost) AS incident_cost,
           SUM(idle_hours) AS idle_hours,
           SUM(duration_hours) AS duration_hours
    FROM v_trip_facts
    GROUP BY ISNULL(truck_id, 'UNASSIGNED'), dispatch_month_start
),
maint AS (
    SELECT ISNULL(truck_id, 'UNASSIGNED') AS truck_id,
           DATEFROMPARTS(YEAR(maintenance_date), MONTH(maintenance_date), 1) AS month_start,
           COUNT(*) AS maintenance_events,
           SUM(ISNULL(total_cost, 0)) AS maintenance_cost,
           SUM(ISNULL(downtime_hours, 0)) AS downtime_hours
    FROM maintenance_records
    GROUP BY ISNULL(truck_id, 'UNASSIGNED'),
             DATEFROMPARTS(YEAR(maintenance_date), MONTH(maintenance_date), 1)
),
keys AS (
    SELECT truck_id, month_start FROM trip
    UNION
    SELECT truck_id, month_start FROM maint
)
SELECT
    k.truck_id,
    CASE WHEN k.truck_id = 'UNASSIGNED' THEN 1 ELSE 0 END AS is_unassigned,
    tr.unit_number,
    tr.make,
    tr.model_year,
    tr.acquisition_date,
    tr.status AS truck_status,
    tr.home_terminal,
    k.month_start,
    DATEDIFF(MONTH, tr.acquisition_date, k.month_start) / 12.0 AS age_years,
    ISNULL(t.trips, 0) AS trips,
    ISNULL(t.miles, 0) AS miles,
    ISNULL(t.revenue, 0) AS revenue,
    ISNULL(t.surcharges, 0) AS surcharges,
    ISNULL(t.fuel_gallons, 0) AS fuel_gallons,
    ISNULL(t.fuel_cost, 0) AS fuel_cost,
    ISNULL(m.maintenance_events, 0) AS maintenance_events,
    ISNULL(m.maintenance_cost, 0) AS maintenance_cost,
    ISNULL(m.downtime_hours, 0) AS downtime_hours,
    ISNULL(t.incidents, 0) AS incidents,
    ISNULL(t.incident_cost, 0) AS incident_cost,
    ISNULL(t.idle_hours, 0) AS idle_hours,
    ISNULL(t.duration_hours, 0) AS duration_hours,
    CAST(ISNULL(t.miles, 0) AS float) / NULLIF(ISNULL(t.fuel_gallons, 0), 0) AS mpg,
    CAST(ISNULL(t.fuel_cost, 0) + ISNULL(m.maintenance_cost, 0) + ISNULL(t.incident_cost, 0) AS float) AS total_cost,
    CAST(ISNULL(t.revenue, 0) + ISNULL(t.surcharges, 0)
         - ISNULL(t.fuel_cost, 0) - ISNULL(m.maintenance_cost, 0) - ISNULL(t.incident_cost, 0) AS float) AS contribution,
    CAST(ISNULL(t.fuel_cost, 0) + ISNULL(m.maintenance_cost, 0) + ISNULL(t.incident_cost, 0) AS float)
        / NULLIF(ISNULL(t.miles, 0), 0) AS cost_per_mile,
    CAST(ISNULL(t.revenue, 0) + ISNULL(t.surcharges, 0) AS float)
        / NULLIF(ISNULL(t.miles, 0), 0) AS revenue_per_mile,
    CAST(ISNULL(t.idle_hours, 0) AS float) / NULLIF(ISNULL(t.duration_hours, 0), 0) AS idle_share
FROM keys k
LEFT JOIN trip t ON t.truck_id = k.truck_id AND t.month_start = k.month_start
LEFT JOIN maint m ON m.truck_id = k.truck_id AND m.month_start = k.month_start
LEFT JOIN trucks tr ON tr.truck_id = k.truck_id;
GO

/* =====================================================================
   6. v_truck_lifecycle
   ===================================================================== */

/* ---------- v_truck_lifecycle (replaces section B4 of the additions file) ----------
   Unassigned trips are excluded: lifetime miles is meaningless for a pseudo-truck.
   lifetime_miles = odometer at acquisition + cumulative miles in this data;
   understated for trucks acquired before the data starts. */
IF OBJECT_ID('v_truck_lifecycle', 'V') IS NOT NULL
    DROP VIEW v_truck_lifecycle;
GO

CREATE VIEW v_truck_lifecycle AS
WITH base AS (
    SELECT
        c.*,
        CAST(ISNULL(tr.acquisition_mileage, 0) AS bigint)
          + SUM(CAST(c.miles AS bigint)) OVER (PARTITION BY c.truck_id ORDER BY c.month_start
                                               ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS lifetime_miles,
        SUM(c.total_cost) OVER (PARTITION BY c.truck_id ORDER BY c.month_start
                                ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS cumulative_cost,
        SUM(c.revenue + c.surcharges) OVER (PARTITION BY c.truck_id ORDER BY c.month_start
                                            ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS cumulative_revenue
    FROM v_truck_cost c
    LEFT JOIN trucks tr ON tr.truck_id = c.truck_id
    WHERE c.is_unassigned = 0
)
SELECT
    b.*,
    -- age bands are a starting point: adjust after looking at the age distribution
    CASE WHEN b.age_years IS NULL THEN '0. Unknown'
         WHEN b.age_years < 1     THEN '1. Under 1 yr'
         WHEN b.age_years < 3     THEN '2. 1-3 yrs'
         WHEN b.age_years < 5     THEN '3. 3-5 yrs'
         WHEN b.age_years < 8     THEN '4. 5-8 yrs'
         ELSE                          '5. 8+ yrs' END AS age_bucket,
    CASE WHEN b.age_years IS NULL THEN 0
         WHEN b.age_years < 1     THEN 1
         WHEN b.age_years < 3     THEN 2
         WHEN b.age_years < 5     THEN 3
         WHEN b.age_years < 8     THEN 4
         ELSE 5 END AS age_bucket_sort,
    NTILE(4) OVER (ORDER BY b.lifetime_miles) AS lifetime_miles_quartile,   -- data-driven mileage bands
    CASE WHEN b.contribution < 0 THEN 1 ELSE 0 END AS is_loss_month
FROM base b;
GO

/* =====================================================================
   7. v_driver_month
   ===================================================================== */

IF OBJECT_ID('v_driver_month', 'V') IS NOT NULL
    DROP VIEW v_driver_month;
GO

CREATE VIEW v_driver_month AS
WITH trip AS (
    SELECT ISNULL(driver_id, 'UNASSIGNED') AS driver_id,
           dispatch_month_start AS month_start,
           COUNT(*) AS trips,
           SUM(miles) AS miles,
           SUM(revenue) AS revenue,
           SUM(fuel_surcharge + accessorial_charges) AS surcharges,
           SUM(fuel_gallons) AS fuel_gallons,
           SUM(fuel_cost) AS fuel_cost,
           SUM(idle_hours) AS idle_hours,
           SUM(duration_hours) AS duration_hours
    FROM v_trip_facts
    GROUP BY ISNULL(driver_id, 'UNASSIGNED'), dispatch_month_start
),
delivery AS (
    SELECT ISNULL(t.driver_id, 'UNASSIGNED') AS driver_id,
           DATEFROMPARTS(YEAR(t.dispatch_date), MONTH(t.dispatch_date), 1) AS month_start,
           COUNT(*) AS deliveries,
           SUM(CAST(de.on_time_flag AS int)) AS on_time_deliveries,
           AVG(CAST(de.on_time_flag AS decimal(9,4))) AS on_time_rate,
           SUM(CAST(ISNULL(de.detention_minutes, 0) AS int)) AS detention_minutes
    FROM delivery_events de
    JOIN trips t ON t.trip_id = de.trip_id
    WHERE de.event_type = 'Delivery'
    GROUP BY ISNULL(t.driver_id, 'UNASSIGNED'),
             DATEFROMPARTS(YEAR(t.dispatch_date), MONTH(t.dispatch_date), 1)
),
incident AS (
    SELECT ISNULL(driver_id, 'UNASSIGNED') AS driver_id,
           DATEFROMPARTS(YEAR(incident_date), MONTH(incident_date), 1) AS month_start,
           COUNT(*) AS incidents,
           SUM(CASE WHEN at_fault_flag = 1 THEN 1 ELSE 0 END) AS at_fault_incidents,
           SUM(ISNULL(vehicle_damage_cost, 0) + ISNULL(cargo_damage_cost, 0)) AS incident_cost
    FROM safety_incidents
    GROUP BY ISNULL(driver_id, 'UNASSIGNED'),
             DATEFROMPARTS(YEAR(incident_date), MONTH(incident_date), 1)
),
keys AS (
    SELECT driver_id, month_start FROM trip
    UNION
    SELECT driver_id, month_start FROM delivery
    UNION
    SELECT driver_id, month_start FROM incident
)
SELECT
    k.driver_id,
    CASE WHEN k.driver_id = 'UNASSIGNED' THEN 1 ELSE 0 END AS is_unassigned,
    d.first_name + ' ' + d.last_name AS driver_name,
    d.employment_status,
    d.cdl_class,
    d.years_experience,
    d.hire_date,
    d.home_terminal,
    k.month_start,
    DATEDIFF(MONTH, d.hire_date, k.month_start) AS tenure_months,
    ISNULL(t.trips, 0) AS trips,
    ISNULL(t.miles, 0) AS miles,
    ISNULL(t.revenue, 0) AS revenue,
    ISNULL(t.surcharges, 0) AS surcharges,
    ISNULL(t.fuel_gallons, 0) AS fuel_gallons,
    ISNULL(t.fuel_cost, 0) AS fuel_cost,
    ISNULL(t.idle_hours, 0) AS idle_hours,
    ISNULL(t.duration_hours, 0) AS duration_hours,
    ISNULL(dl.deliveries, 0) AS deliveries,
    ISNULL(dl.on_time_deliveries, 0) AS on_time_deliveries,
    ISNULL(dl.deliveries, 0) - ISNULL(dl.on_time_deliveries, 0) AS late_deliveries,
    CAST(dl.on_time_rate AS float) AS on_time_rate,
    ISNULL(dl.detention_minutes, 0) AS detention_minutes,
    ISNULL(i.incidents, 0) AS incidents,
    ISNULL(i.at_fault_incidents, 0) AS at_fault_incidents,
    ISNULL(i.incident_cost, 0) AS incident_cost,
    CAST(ISNULL(t.miles, 0) AS float) / NULLIF(ISNULL(t.fuel_gallons, 0), 0) AS mpg,
    CAST(ISNULL(t.revenue, 0) + ISNULL(t.surcharges, 0) AS float)
        / NULLIF(ISNULL(t.trips, 0), 0) AS revenue_per_trip,
    CAST(ISNULL(i.incidents, 0) AS float) * 100000.0
        / NULLIF(ISNULL(t.miles, 0), 0) AS incidents_per_100k_miles,
    CAST(ISNULL(t.idle_hours, 0) AS float) / NULLIF(ISNULL(t.duration_hours, 0), 0) AS idle_share
FROM keys k
LEFT JOIN trip t ON t.driver_id = k.driver_id AND t.month_start = k.month_start
LEFT JOIN delivery dl ON dl.driver_id = k.driver_id AND dl.month_start = k.month_start
LEFT JOIN incident i ON i.driver_id = k.driver_id AND i.month_start = k.month_start
LEFT JOIN drivers d ON d.driver_id = k.driver_id;
GO

/* =====================================================================
   8. v_customer_value
   ===================================================================== */

IF OBJECT_ID('v_customer_value', 'V') IS NOT NULL
    DROP VIEW v_customer_value;
GO

CREATE VIEW v_customer_value AS
WITH loadagg AS (
    SELECT customer_id,
           load_month_start AS month_start,
           COUNT(DISTINCT load_id) AS loads,
           COUNT(*) AS trips,
           SUM(miles) AS miles,
           SUM(revenue) AS revenue,
           SUM(fuel_surcharge + accessorial_charges) AS surcharges,
           SUM(fuel_cost) AS fuel_cost,
           SUM(incidents) AS incidents,
           SUM(incident_cost) AS incident_cost
    FROM v_trip_facts
    GROUP BY customer_id, load_month_start
),
delivery AS (
    SELECT l.customer_id,
           DATEFROMPARTS(YEAR(l.load_date), MONTH(l.load_date), 1) AS month_start,
           COUNT(*) AS deliveries,
           SUM(CAST(de.on_time_flag AS int)) AS on_time_deliveries,
           AVG(CAST(de.on_time_flag AS decimal(9,4))) AS on_time_rate,
           SUM(CAST(ISNULL(de.detention_minutes, 0) AS int)) AS detention_minutes
    FROM delivery_events de
    JOIN loads l ON l.load_id = de.load_id
    WHERE de.event_type = 'Delivery'
    GROUP BY l.customer_id, DATEFROMPARTS(YEAR(l.load_date), MONTH(l.load_date), 1)
),
keys AS (
    SELECT customer_id, month_start FROM loadagg
    UNION
    SELECT customer_id, month_start FROM delivery
)
SELECT
    k.customer_id,
    c.customer_name,
    c.customer_type,
    c.account_status,
    c.primary_freight_type,
    c.credit_terms_days,
    c.annual_revenue_potential,
    k.month_start,
    ISNULL(la.loads, 0) AS loads,
    ISNULL(la.trips, 0) AS trips,
    ISNULL(la.miles, 0) AS miles,
    ISNULL(la.revenue, 0) AS revenue,
    ISNULL(la.surcharges, 0) AS surcharges,
    ISNULL(la.fuel_cost, 0) AS fuel_cost,
    ISNULL(la.incidents, 0) AS incidents,
    ISNULL(la.incident_cost, 0) AS incident_cost,
    CAST(ISNULL(la.revenue, 0) + ISNULL(la.surcharges, 0)
         - ISNULL(la.fuel_cost, 0) - ISNULL(la.incident_cost, 0) AS float) AS contribution,
    ISNULL(dl.deliveries, 0) AS deliveries,
    ISNULL(dl.on_time_deliveries, 0) AS on_time_deliveries,
    ISNULL(dl.deliveries, 0) - ISNULL(dl.on_time_deliveries, 0) AS late_deliveries,
    CAST(dl.on_time_rate AS float) AS on_time_rate,
    ISNULL(dl.detention_minutes, 0) AS detention_minutes,
    CAST(ISNULL(la.revenue, 0) + ISNULL(la.surcharges, 0) AS float)
        / NULLIF(ISNULL(la.loads, 0), 0) AS revenue_per_load,
    CAST(ISNULL(la.revenue, 0) + ISNULL(la.surcharges, 0)
         - ISNULL(la.fuel_cost, 0) - ISNULL(la.incident_cost, 0) AS float)
        / NULLIF(ISNULL(la.loads, 0), 0) AS contribution_per_load,
    CAST(ISNULL(la.revenue, 0) + ISNULL(la.surcharges, 0)
         - ISNULL(la.fuel_cost, 0) - ISNULL(la.incident_cost, 0) AS float)
        / NULLIF(ISNULL(la.miles, 0), 0) AS contribution_per_mile,
    CAST(ISNULL(dl.detention_minutes, 0) AS float)
        / NULLIF(ISNULL(dl.deliveries, 0), 0) AS detention_per_delivery
FROM keys k
LEFT JOIN loadagg la ON la.customer_id = k.customer_id AND la.month_start = k.month_start
LEFT JOIN delivery dl ON dl.customer_id = k.customer_id AND dl.month_start = k.month_start
LEFT JOIN customers c ON c.customer_id = k.customer_id;
GO

/* =====================================================================
   9. v_data_quality
   ===================================================================== */

IF OBJECT_ID('v_data_quality', 'V') IS NOT NULL DROP VIEW v_data_quality;
GO
CREATE VIEW v_data_quality AS
SELECT check_name,
       expected_value,
       actual_value,
       CASE WHEN ABS(actual_value - expected_value) <= 0.0001 * ABS(expected_value) + 0.01
            THEN 'Pass' ELSE 'Fail' END AS status
FROM (
    SELECT 'v_trip_facts rows equal trips rows' AS check_name,
           CAST((SELECT COUNT(*) FROM trips) AS decimal(20,2)) AS expected_value,
           CAST((SELECT COUNT(*) FROM v_trip_facts) AS decimal(20,2)) AS actual_value
    UNION ALL
    SELECT 'Total miles: v_trip_facts equals trips',
           CAST((SELECT SUM(CAST(actual_distance_miles AS bigint)) FROM trips) AS decimal(20,2)),
           CAST((SELECT SUM(CAST(miles AS bigint)) FROM v_trip_facts) AS decimal(20,2))
    UNION ALL
    SELECT 'Linked incident cost: v_trip_facts equals safety_incidents',
           CAST((SELECT SUM(ISNULL(vehicle_damage_cost, 0) + ISNULL(cargo_damage_cost, 0))
                   FROM safety_incidents WHERE trip_id IS NOT NULL) AS decimal(20,2)),
           CAST((SELECT SUM(incident_cost) FROM v_trip_facts) AS decimal(20,2))
    UNION ALL
    SELECT 'One delivery row per trip in v_delivery_performance',
           CAST((SELECT COUNT(*) FROM trips) AS decimal(20,2)),
           CAST((SELECT COUNT(*) FROM v_delivery_performance) AS decimal(20,2))
    UNION ALL
    SELECT 'Unparseable actual delivery datetimes',
           CAST(0 AS decimal(20,2)),
           CAST((SELECT COUNT(*) FROM delivery_events
                  WHERE event_type = 'Delivery' AND TRY_CAST(actual_datetime AS datetime2) IS NULL) AS decimal(20,2))
    UNION ALL
    SELECT 'On-time deliveries: v_driver_month equals delivery_events',
           CAST((SELECT SUM(CAST(on_time_flag AS int)) FROM delivery_events WHERE event_type = 'Delivery') AS decimal(20,2)),
           CAST((SELECT SUM(on_time_deliveries) FROM v_driver_month) AS decimal(20,2))
    UNION ALL
    SELECT 'Deliveries: v_customer_value equals delivery_events',
           CAST((SELECT COUNT(*) FROM delivery_events WHERE event_type = 'Delivery') AS decimal(20,2)),
           CAST((SELECT SUM(deliveries) FROM v_customer_value) AS decimal(20,2))
    UNION ALL
    SELECT 'Maintenance cost: v_truck_cost equals maintenance_records',
           CAST((SELECT SUM(ISNULL(total_cost, 0)) FROM maintenance_records) AS decimal(20,2)),
           CAST((SELECT SUM(maintenance_cost) FROM v_truck_cost) AS decimal(20,2))
    UNION ALL
    SELECT 'Contribution: v_lane_profit equals v_trip_facts',
           CAST((SELECT SUM(revenue + fuel_surcharge + accessorial_charges - fuel_cost - incident_cost) FROM v_trip_facts) AS decimal(20,2)),
           CAST((SELECT SUM(contribution) FROM v_lane_profit) AS decimal(20,2))
    UNION ALL
    SELECT 'Revenue: v_customer_value equals v_trip_facts',
           CAST((SELECT SUM(revenue) FROM v_trip_facts) AS decimal(20,2)),
           CAST((SELECT SUM(revenue) FROM v_customer_value) AS decimal(20,2))
    UNION ALL
    SELECT 'Miles: v_truck_cost equals v_trip_facts',
           CAST((SELECT SUM(CAST(miles AS bigint)) FROM v_trip_facts) AS decimal(20,2)),
           CAST((SELECT SUM(CAST(miles AS bigint)) FROM v_truck_cost) AS decimal(20,2))
    UNION ALL
    SELECT 'Miles: v_driver_month equals v_trip_facts',
           CAST((SELECT SUM(CAST(miles AS bigint)) FROM v_trip_facts) AS decimal(20,2)),
           CAST((SELECT SUM(CAST(miles AS bigint)) FROM v_driver_month) AS decimal(20,2))
) q;
GO
