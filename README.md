# Logistics Operations Analytics

**SQL Server + Power BI: from 14 raw tables to a decision dashboard for a trucking company**

I built this end to end on a public Kaggle dataset of trucking operations (2022 to 2024): data profiling and shaping in SQL Server, a validated analytics layer, a Power BI star schema with 42 DAX measures, and a six-page report that ends in business recommendations. It is a portfolio project, not a client engagement.

![Overview page](powerbi/screenshots/01_overview.png)

## Highlights

| | |
|---|---|
| Trips analysed | 85,410 (2022 to 2024), 122.2 million miles |
| Revenue / contribution | 298.6M / 222.1M (contribution = revenue minus fuel and incident costs) |
| SQL objects | 1 helper view, 6 analysis views, 5 dimensions, 1 quality view |
| Automated reconciliation checks | 12, all passing |
| Power BI | 17 relationships, 42 measures, 6 report pages |

**What the analysis found**

- Fuel is about 25% of revenue and about 90% of recorded running cost per mile.
- Contribution per mile rose from about 1.77 (2022) to 1.87 (2024). Cheaper diesel (about 4.20 to 3.65 dollars a gallon) explains most of the 10-cent gain; revenue stayed flat at about 8.3M a month.
- The best lane earns about 2.3 times the worst per mile (1.07 to 2.42).
- Only 44.6% of deliveries land within 2 hours of schedule, and the rate barely moves by lane, customer, weekday or driver group, so it is a network-wide scheduling issue.

## Business problem and questions

A trucking company runs about 85,000 loads over three years. I wanted to answer the questions an operations or finance lead would ask:

| # | Question | Where it is answered |
|---|---|---|
| 1 | How is the business performing, and how has it changed? | Overview |
| 2 | Which lanes make money per mile, and which earn least? | Lanes |
| 3 | What drives late deliveries? | Reliability |
| 4 | What do trucks cost to run, and does age matter? | Fleet |
| 5 | Do driver tenure and home terminal affect performance? | Drivers |
| 6 | Which customers matter, and is revenue concentrated? | Customers |

## Dataset

[Logistics Operations Database](https://www.kaggle.com/datasets/yogape/logistics-operations-database) by yogape on Kaggle (see the Kaggle page for the licence). 14 CSV tables:

| Table | One row is | Used for |
|---|---|---|
| loads | one booked shipment | revenue, surcharges, customer, route |
| trips | one execution of a load (1:1 with loads) | miles, gallons, idle time, driver, truck, dispatch date |
| delivery_events | one pickup or delivery event (only Delivery rows used) | scheduled and actual time, on-time flag, detention |
| fuel_purchases | one fuel transaction | monthly fuel price |
| maintenance_records | one service on a truck (no trip id) | maintenance cost and downtime |
| safety_incidents | one incident linked to a trip | damage cost |
| drivers, trucks, customers, routes | one entity each | dimensions |
| trailers, facilities | one entity each | not used in this version |
| driver_monthly_metrics, truck_utilization_metrics | the dataset's own monthly aggregates | cross-checks |

## Architecture

```
14 source tables  ->  SQL Server model  ->  Power BI star schema  ->  6-page report
 (CSV, unchanged)     helper view,          5 facts, 5 dimensions,    findings and
                      analysis views,       17 relationships,         recommendations
                      dimensions,           42 measures
                      12 quality checks
```

**Design principles**
- **Price a trip once.** `v_trip_facts` holds revenue, fuel cost and incident cost per trip, and every other view sums from it, so totals agree on every page.
- **Ratios from sums.** A rate such as On-Time % is the sum of the top divided by the sum of the bottom, never an average of row-level rates.
- **Reconcile everything.** Every view is checked against its source table by `v_data_quality`.

## Data preparation and quality

| Issue | What I did | Why |
|---|---|---|
| Delivery timestamps stored as text | Converted with `TRY_CAST`; none failed | Delay and weekday analysis need real dates |
| Missing numeric values in trips and loads | Treated as zero inside sums | Missing values would break totals |
| Several incidents per trip | Rolled up to one row per trip before joining | A direct join would multiply trips and overstate revenue |
| Maintenance has no trip id | Attached to a truck and month | The only link the data supports |
| Trips with no truck (1,672) or driver (1,714), about 2% each | Kept under an `UNASSIGNED` placeholder with an `is_unassigned` flag | Totals still reconcile; rankings can exclude them |
| Personal fields (licence numbers, birth dates, fuel card numbers) | Left out of every view and dimension | Personal data does not belong in a report |
| 200 customer accounts share 107 names | Added a unique account label (name plus id) in Power BI | Charts group accounts, not names |
| Revenue: rate card or recorded? | Compared both; used booked `loads.revenue` (matches the rate card on typical miles within 0.02%) | Recorded values beat reconstructed ones |
| No fuel cost per trip | Priced trip gallons at the weighted purchase price of the dispatch month | Diesel fell from about 4.20 to 3.65 dollars a gallon, so one average price would distort each year |
| The source on-time flag | Decoded as a two-hour window; delays measured to the second | The three delay classes match the flag exactly (0 mismatches) |

**Validation.** All 12 checks in `v_data_quality` pass.

| Check | Source | View |
|---|---|---|
| Trips | 85,410 | 85,410 |
| Miles | 122,159,201 | 122,159,201 |
| Revenue | 262,525,800.33 | 262,525,800.33 |
| Linked incident cost | 2,653,171.83 | 2,653,171.83 |
| Maintenance cost | 5,730,573.28 | 5,730,573.28 |
| On-time deliveries | 38,102 | 38,102 |
| Contribution, lane view against helper view | 222,079,700.09 | 222,079,700.09 |

## SQL model

| Object | One row is | Purpose |
|---|---|---|
| `v_trip_facts` | a trip | The helper: revenue, fuel cost and incident cost priced once |
| `v_delivery_performance` | a delivery | Delay in minutes, on-time flag, delay class |
| `v_lane_profit` | a lane per month | Contribution per mile by lane |
| `v_truck_cost` | a truck per month | Running cost, maintenance, contribution |
| `v_truck_lifecycle` | a truck per month | Adds lifetime miles, age and mileage bands, loss flag |
| `v_driver_month` | a driver per month | Trips, on-time counts, incidents, tenure |
| `v_customer_value` | a customer per month | Revenue, contribution, on-time, detention |
| `dim_date`, `dim_driver`, `dim_truck`, `dim_customer`, `dim_route` | a day or an entity | Clean lookups for Power BI |
| `v_data_quality` | a check | Source against view, Pass or Fail |

**Columns I derived**

| Column | Meaning |
|---|---|
| `fuel_cost` | Trip gallons times the dispatch month's weighted purchase price |
| `delay_minutes` | Actual minus scheduled delivery time, measured in seconds (negative is early) |
| `delay_class` | Early (over 2h), Within 2h window, Late (over 2h) |
| `delay_hour_bin` | Whole hours from schedule, for the delay histogram |
| `age_years`, `age_bucket` | Truck age at the month, and its band |
| `lifetime_miles` | Odometer at acquisition plus the running total of miles in the data |
| `lifetime_miles_quartile` | 1 to 4, the quarter of truck-months by lifetime miles |
| `is_loss_month` | 1 when a truck-month's contribution is negative |
| `tenure_months` | Months between a driver's hire date and the month |
| `is_unassigned` | 1 for the placeholder truck or driver |

## Power BI model

Star schema: five fact tables around five dimensions, with a marked date table and a dedicated measures table. Facts never connect to each other.

| Fact table | Relationships (many to one, single direction) |
|---|---|
| `v_trip_facts` | `route_id`, `customer_id`, `driver_id`, `truck_id`, `load_date` (active), `dispatch_date` (inactive) |
| `v_delivery_performance` | `route_id`, `customer_id`, `driver_id`, `truck_id`, `delivery_date` |
| `v_truck_lifecycle` | `truck_id`, `month_start` |
| `v_driver_month` | `driver_id`, `month_start` |
| `v_customer_value` | `customer_id`, `month_start` |

**The 42 measures** (DAX in [`powerbi/measures.md`](powerbi/measures.md))

| Group | Measure | Meaning |
|---|---|---|
| Trips and money | Revenue | Booked revenue plus fuel surcharges plus accessorial charges |
| | Fuel Cost | Estimated fuel cost of the trips |
| | Incident Cost | Vehicle plus cargo damage on linked incidents |
| | Contribution | Revenue minus Fuel Cost minus Incident Cost |
| | Contribution Margin % | Contribution divided by Revenue |
| | Miles | Actual miles driven |
| | Contribution per Mile | Contribution divided by Miles |
| | Loads | Number of distinct loads |
| | MPG | Miles per gallon, from totals |
| | Incidents per 100k Miles | Incident rate comparable across mileage |
| | Contribution PY | Contribution for the same dates a year earlier |
| | Contribution YoY % | Year-over-year change in contribution |
| | Waterfall Value | Value for each step of the revenue waterfall |
| Deliveries | Deliveries | Number of deliveries |
| | On-Time % | Share within 2 hours of schedule |
| | Early Over 2h % | Share more than 2 hours early |
| | Late Over 2h % | Share more than 2 hours late |
| | Avg Delay When Late (min) | Average delay of the more-than-2-hours-late deliveries |
| | Detention per Delivery | Average detention minutes |
| Trucks | Fleet Miles | Miles of identified trucks |
| | Truck Cost per Mile | Fuel plus maintenance plus incidents, per mile |
| | Maint Cost per Mile | Maintenance cost per mile |
| | Truck MPG | Fuel efficiency of trucks |
| | Truck Contribution | Revenue after fuel, maintenance and incidents |
| | Avg Downtime per Truck-Month | Average maintenance downtime hours |
| | Loss Truck-Months | Truck-months with negative contribution |
| | Loss Share | Loss Truck-Months over all truck-months |
| | Lifetime Miles | Largest accumulated mileage in the filter |
| Drivers | Driver Miles | Miles driven |
| | Driver Trips | Trips completed |
| | Driver On-Time % | On-time deliveries over deliveries |
| | Driver Incidents per 100k | Incidents per 100,000 miles |
| | Driver MPG | Fuel efficiency of drivers |
| | Idle Share | Idle hours over trip hours |
| Customers | Customer Revenue | Revenue plus surcharges and accessorials |
| | Customer Contribution | Revenue minus fuel and incident costs |
| | Customer Loads | Number of loads |
| | Customer Contribution per Load | Value of an average shipment |
| | Customer Deliveries | Number of deliveries |
| | Customer On-Time % | On-time deliveries over deliveries |
| | Customer Detention per Delivery | Average detention minutes |
| | Top 10 Revenue Share | Revenue share of the ten largest customers |

## The report

| Page | Headline | Main visuals |
|---|---|---|
| 1 Overview | Revenue is flat at about 8.3M a month; contribution per mile rose from 1.77 to 1.87 as fuel prices fell | KPI cards, revenue waterfall, monthly revenue and contribution per mile, contribution by month for each year, delivery timing donut, contribution by customer type |
| 2 Lanes | Every lane makes money per mile, but the best earns 2.3 times the worst | Distance against contribution per mile, lanes above and below the fleet average, quarterly contribution per mile matrix, incidents per lane |
| 3 Reliability | About 45% of deliveries land within 2 hours of schedule, and no lane, customer or weekday stands apart | Deliveries by hours early or late, on-time rate by month, weekday, freight type and lane, timing mix by month |
| 4 Fleet | Fuel is about 90% of truck running cost per mile; maintenance per mile stays flat as trucks age | Cost per mile by make and year, maintenance cost by make, miles by make, decomposition tree by age, make and terminal |
| 5 Drivers | Tenure and terminal make little difference to on-time rate; veterans show fewer incidents, on small counts | Tenure mix by terminal, on-time rate and efficiency by tenure, incidents by tenure, decomposition tree |
| 6 Customers | Revenue is spread evenly across 200 customers: the top 10 bring 5.7% | Customer scorecard, revenue by freight type, scatter of revenue against contribution per load, detention by customer |

![Lanes](powerbi/screenshots/02_lanes.png)
![Reliability](powerbi/screenshots/03_reliability.png)
![Fleet](powerbi/screenshots/04_fleet.png)
![Drivers](powerbi/screenshots/05_drivers.png)
![Customers](powerbi/screenshots/06_customers.png)

## Key findings and recommendations

| Finding | Evidence | Recommendation |
|---|---|---|
| Fuel is the main margin lever | 73.9M, 25% of revenue, about 90% of recorded running cost per mile; fuel surcharges recover about 41% of it | Review surcharge terms and track mpg. At the recorded 18.9M gallons, a 0.50 dollar diesel rise costs about 9.5M over three years, and a 5% mpg gain saves about 3.5M (illustrative arithmetic, not a forecast) |
| The margin gain came from fuel prices | Contribution per mile up about 10 cents; about 8.5 cents is cheaper diesel at 6.45 mpg | Plan for margin to tighten if diesel rises |
| Lanes differ widely | Contribution per mile from 1.07 to 2.42 | Review pricing on the weakest lanes first |
| Delivery timing is a network issue | 44.6% within 2 hours, 11.0% more than 2 hours early, 44.4% more than 2 hours late (about 4 hours late on average), spread evenly across lanes, customers and weekdays | Improve how schedules and ETAs are set |
| Maintenance is modest and age-neutral | About 0.05 per mile (7% of running cost), flat by truck age; truck cost per mile fell from 0.73 (2022) to 0.63 (2024) with fuel prices | Replacement decisions need more than maintenance cost |
| The customer base is diversified | Top 10 customers bring 5.7% of revenue; contribution per load about 2,600 | No concentration risk |
| Driver groups perform alike | On-time 44% to 45% in every tenure band and terminal; veterans show fewer incidents | Keep monitoring safety by tenure |
| Record-keeping can improve | About 2% of trips lack a truck or driver; recorded fuel purchases exceed trip gallons by 29% | Audit fuel records and require truck and driver on every trip |

## Definitions and scope

- **Contribution** is revenue minus fuel and incident costs (and maintenance in the truck views). It is a comparison measure, not profit: driver pay, insurance and overhead are outside the data.
- **On time** follows the source flag: within 2 hours of the scheduled time, early or late.
- **Months** differ by view on purpose: lane and customer views use the load month, truck and driver views the dispatch month, delivery views the delivery month.
- Fuel cost is estimated from trip gallons. Maintenance is attached to trucks, not trips, so lane and customer contribution exclude it.
- Findings describe this dataset and demonstrate a method.

## Repository

```
logistics-analytics/
  README.md
  sql/
    01_build_model.sql                    final build of every view and dimension
    02_validation_and_diagnostics.sql     12 checks and supporting diagnostics
  powerbi/
    logistics.pbix                        the report
    logistics_theme.json                  colours and fonts
    measures.md                           all DAX
    screenshots/
  docs/
    PORTFOLIO_SUMMARY.md
```

## Skills demonstrated

- **SQL Server:** CTEs, window functions, `NTILE`, `TRY_CAST`, layered views, reconciliation design.
- **Data modelling:** grain control, fact and dimension design, avoiding duplicated rows.
- **Power BI and DAX:** star schema, ratio-safe measures, time intelligence, decomposition tree, matrix and waterfall visuals.
- **Analytical judgement:** decoded a data rule, validated assumptions against source data, and separated real differences from chance.
- **Communication:** page titles written as findings and recommendations tied to evidence.

## Next steps

- Add driver pay, insurance and overhead to move from contribution to profit.
- Link fuel cards to trips so fuel cost is measured, not estimated.
- Test why weak lanes earn less, using rate and distance.
- Add a model that predicts late deliveries.

## Author

Nouran Khaled
