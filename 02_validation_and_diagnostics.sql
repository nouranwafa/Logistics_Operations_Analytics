/* =====================================================================
   Logistics Operations Analytics - validation and diagnostics (SQL Server)

   Run after 01_build_model.sql. Read-only.
     R1  v_data_quality           every row should say Pass
     R2  incidents without a trip
     R3  booked revenue against the rate card
     R4  estimated fuel cost against fuel purchases
     R5  diesel price by month
     R6  on_time_flag against the delay
     A10-A13  cross-checks against the dataset's own monthly tables, column caps
     E1-E3    on-time rule, maintenance in months without trips, unassigned trips
   ===================================================================== */

/* ---------- 3. RESULTS ---------- */

-- R1. Every row should say Pass
SELECT * FROM v_data_quality;
GO

-- R2 (A4). Incidents that cannot be tied to a trip
SELECT COUNT(*)                                                         AS incidents_total,
       SUM(CASE WHEN trip_id IS NULL THEN 1 ELSE 0 END)                 AS incidents_without_trip,
       CAST(SUM(CASE WHEN trip_id IS NULL
                     THEN ISNULL(vehicle_damage_cost, 0) + ISNULL(cargo_damage_cost, 0)
                     ELSE 0 END) AS decimal(18,2))                      AS cost_without_trip
FROM safety_incidents;
GO

-- R3 (A5). Revenue: rate-card method vs the loads.revenue column
SELECT CAST(SUM(ISNULL(l.revenue, 0)) AS decimal(18,2))                                                AS loads_revenue,
       CAST(SUM(ISNULL(r.base_rate_per_mile, 0) * ISNULL(t.actual_distance_miles, 0)) AS decimal(18,2)) AS ratecard_revenue,
       CAST(100.0 * SUM(ISNULL(r.base_rate_per_mile, 0) * ISNULL(t.actual_distance_miles, 0))
            / NULLIF(SUM(ISNULL(l.revenue, 0)), 0) AS decimal(9,2))                                    AS ratecard_pct_of_loads_revenue,
       SUM(CASE WHEN l.revenue IS NULL OR l.revenue = 0 THEN 1 ELSE 0 END)                             AS loads_with_no_revenue
FROM trips t
JOIN loads  l ON l.load_id  = t.load_id
JOIN routes r ON r.route_id = l.route_id;
GO

-- R4 (A6). Fuel: estimated (gallons x average price) vs actual purchases
SELECT (SELECT CAST(SUM(total_cost) AS decimal(18,2)) FROM fuel_purchases)  AS purchases_cost,
       (SELECT CAST(SUM(fuel_cost)  AS decimal(18,2)) FROM v_trip_facts)    AS estimated_cost,
       (SELECT CAST(SUM(gallons)    AS decimal(18,2)) FROM fuel_purchases)  AS purchased_gallons,
       (SELECT CAST(SUM(fuel_gallons) AS decimal(18,2)) FROM v_trip_facts)  AS trip_gallons,
       (SELECT COUNT(*) FROM trips t
         WHERE NOT EXISTS (SELECT 1 FROM fuel_purchases f WHERE f.trip_id = t.trip_id)) AS trips_without_fuel_purchase;
GO

-- R5 (A6b). Does the diesel price move over time?
SELECT DATEFROMPARTS(YEAR(purchase_date), MONTH(purchase_date), 1) AS month_start,
       AVG(price_per_gallon) AS avg_price_per_gallon,
       COUNT(*)              AS purchases
FROM fuel_purchases
GROUP BY DATEFROMPARTS(YEAR(purchase_date), MONTH(purchase_date), 1)
ORDER BY month_start;
GO

-- R6 (A8). Does on_time_flag agree with the timestamps?
SELECT on_time_flag,
       CASE WHEN delay_minutes IS NULL THEN '0. no actual time'
            WHEN delay_minutes <= 0    THEN '1. early or on time'
            WHEN delay_minutes <= 15   THEN '2. 1-15 min late'
            WHEN delay_minutes <= 60   THEN '3. 16-60 min late'
            ELSE                            '4. over 60 min late' END AS delay_bucket,
       COUNT(*) AS n
FROM v_delivery_performance
GROUP BY on_time_flag,
         CASE WHEN delay_minutes IS NULL THEN '0. no actual time'
              WHEN delay_minutes <= 0    THEN '1. early or on time'
              WHEN delay_minutes <= 15   THEN '2. 1-15 min late'
              WHEN delay_minutes <= 60   THEN '3. 16-60 min late'
              ELSE                            '4. over 60 min late' END
ORDER BY on_time_flag, delay_bucket;
GO


/* ---------- 4. CROSS-CHECKS ---------- */

-- A10. Lane view vs helper view
SELECT (SELECT CAST(SUM(contribution) AS decimal(18,2)) FROM v_lane_profit) AS lane_view_contribution,
       (SELECT CAST(SUM(revenue + fuel_surcharge + accessorial_charges - fuel_cost - incident_cost) AS decimal(18,2))
          FROM v_trip_facts)                                                  AS helper_contribution;
GO

-- A11. Your views vs the dataset's own monthly metric tables
SELECT (SELECT SUM(miles) FROM v_driver_month)                                    AS driver_miles_view,
       (SELECT SUM(total_miles) FROM driver_monthly_metrics)                      AS driver_miles_dataset,
       (SELECT SUM(miles) FROM v_truck_cost)                                      AS truck_miles_view,
       (SELECT SUM(total_miles) FROM truck_utilization_metrics)                   AS truck_miles_dataset,
       (SELECT CAST(SUM(maintenance_cost) AS decimal(18,2)) FROM v_truck_cost)   AS maintenance_view,
       (SELECT CAST(SUM(maintenance_cost) AS decimal(18,2)) FROM truck_utilization_metrics) AS maintenance_dataset;
GO

-- A12. tinyint columns that may be capped at 255
SELECT (SELECT MAX(accessorial_charges) FROM loads)                              AS accessorial_max,
       (SELECT COUNT(*) FROM loads WHERE accessorial_charges = 255)              AS accessorial_at_255,
       (SELECT MAX(detention_minutes) FROM delivery_events)                      AS detention_max,
       (SELECT COUNT(*) FROM delivery_events WHERE detention_minutes = 255)      AS detention_at_255;
GO

-- A13. Truck-months before the truck's acquisition date (should be 0)
SELECT COUNT(*) AS truck_months_before_acquisition
FROM v_truck_cost
WHERE age_years < 0;
GO


-- E1. The on-time flag is 1 exactly when a delivery is within 2 hours of schedule (expect 0)
SELECT COUNT(*) AS flag_vs_class_mismatches
FROM v_delivery_performance
WHERE on_time_flag <> CASE WHEN delay_class = '2. Within 2h window' THEN 1 ELSE 0 END;
GO

-- E2. Maintenance in truck-months with no trips (explains why the dataset's own monthly
--     truck table shows less maintenance than maintenance_records)
SELECT CAST(SUM(maintenance_cost) AS decimal(18,2)) AS maintenance_in_months_without_trips
FROM v_truck_cost
WHERE trips = 0;
GO

-- E3. Trips with no truck or no driver, kept under UNASSIGNED
SELECT 'truck' AS dimension, SUM(trips) AS unassigned_trips, SUM(miles) AS unassigned_miles
FROM v_truck_cost WHERE is_unassigned = 1
UNION ALL
SELECT 'driver', SUM(trips), SUM(miles)
FROM v_driver_month WHERE is_unassigned = 1;
GO
