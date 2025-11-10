;; title: hdd-oracle
;; version: 1.0.0
;; summary: Heating Degree Days Oracle for temperature data and anomaly tracking
;; description: Records and validates temperature data, calculates HDD metrics,
;;              and tracks temperature anomaly persistence for energy demand modeling

;; constants
;;
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-authorized (err u101))
(define-constant err-invalid-temperature (err u102))
(define-constant err-future-date (err u103))
(define-constant err-data-exists (err u104))
(define-constant err-no-data (err u105))
(define-constant err-invalid-baseline (err u106))

;; Base temperature for HDD calculation (65F = 650 in our system, scaled by 10)
(define-constant base-temperature u650)

;; Temperature bounds for validation (-50F to 120F, scaled by 10)
(define-constant min-valid-temp -500)
(define-constant max-valid-temp 1200)

;; data vars
;;
(define-data-var contract-paused bool false)
(define-data-var baseline-temp uint u650)
(define-data-var data-submission-count uint u0)

;; data maps
;;

;; Map of authorized data providers
(define-map authorized-providers principal bool)

;; Temperature data records by date and region
;; Key: {date: uint, region: string-ascii}
;; Value: temperature in tenths of degrees (e.g., 325 = 32.5F)
(define-map temperature-data
  { date: uint, region: (string-ascii 50) }
  { 
    temp: int, 
    hdd: uint, 
    submitted-by: principal,
    block-height: uint,
    verified: bool
  }
)

;; HDD aggregates by date and region
(define-map hdd-aggregates
  { date: uint, region: (string-ascii 50) }
  { 
    total-hdd: uint,
    data-points: uint,
    avg-temp: int
  }
)

;; Temperature anomaly tracking (persistence over multiple days)
(define-map anomaly-tracking
  { start-date: uint, region: (string-ascii 50) }
  {
    consecutive-days: uint,
    avg-anomaly: int,
    severity: uint
  }
)

;; Regional baseline temperatures
(define-map regional-baselines
  (string-ascii 50)
  uint
)

;; public functions
;;

;; Initialize contract owner as authorized provider
(map-set authorized-providers contract-owner true)

;; Add or remove authorized data providers
(define-public (set-provider-authorization (provider principal) (authorized bool))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (map-set authorized-providers provider authorized))
  )
)

;; Submit temperature data for a specific date and region
(define-public (submit-temperature-data (date uint) (region (string-ascii 50)) (temp int))
  (let
    (
      (is-authorized (default-to false (map-get? authorized-providers tx-sender)))
      (current-height stacks-block-height)
      (baseline (get-regional-baseline region))
      (calculated-hdd (calculate-hdd temp baseline))
    )
    (asserts! (not (var-get contract-paused)) (err u999))
    (asserts! is-authorized err-not-authorized)
    (asserts! (and (>= temp min-valid-temp) (<= temp max-valid-temp)) err-invalid-temperature)
    (asserts! (<= date current-height) err-future-date)
    (asserts! (is-none (map-get? temperature-data {date: date, region: region})) err-data-exists)
    
    ;; Store temperature data
    (map-set temperature-data
      { date: date, region: region }
      {
        temp: temp,
        hdd: calculated-hdd,
        submitted-by: tx-sender,
        block-height: current-height,
        verified: true
      }
    )
    
    ;; Update aggregates
    (update-hdd-aggregate date region calculated-hdd temp)
    
    ;; Track anomalies
    (track-temperature-anomaly date region temp baseline)
    
    ;; Increment submission count
    (var-set data-submission-count (+ (var-get data-submission-count) u1))
    
    (ok calculated-hdd)
  )
)

;; Set regional baseline temperature
(define-public (set-regional-baseline (region (string-ascii 50)) (baseline uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (and (>= baseline u500) (<= baseline u750)) err-invalid-baseline)
    (ok (map-set regional-baselines region baseline))
  )
)

;; Pause or unpause contract
(define-public (set-paused (paused bool))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (var-set contract-paused paused))
  )
)

;; read only functions
;;

;; Get temperature data for a specific date and region
(define-read-only (get-temperature-data (date uint) (region (string-ascii 50)))
  (map-get? temperature-data {date: date, region: region})
)

;; Get HDD aggregate for a specific date and region
(define-read-only (get-hdd-aggregate (date uint) (region (string-ascii 50)))
  (map-get? hdd-aggregates {date: date, region: region})
)

;; Get anomaly tracking data
(define-read-only (get-anomaly-data (start-date uint) (region (string-ascii 50)))
  (map-get? anomaly-tracking {start-date: start-date, region: region})
)

;; Check if a provider is authorized
(define-read-only (is-provider-authorized (provider principal))
  (default-to false (map-get? authorized-providers provider))
)

;; Get regional baseline
(define-read-only (get-regional-baseline (region (string-ascii 50)))
  (default-to (var-get baseline-temp) (map-get? regional-baselines region))
)

;; Get total submission count
(define-read-only (get-submission-count)
  (ok (var-get data-submission-count))
)

;; Calculate HDD for a temperature range
(define-read-only (calculate-hdd-for-range (start-date uint) (end-date uint) (region (string-ascii 50)))
  (ok (fold accumulate-hdd (list start-date) u0))
)

;; private functions
;;

;; Calculate heating degree days
(define-private (calculate-hdd (temp int) (baseline uint))
  (let
    (
      (baseline-int (to-int baseline))
      (diff (- baseline-int temp))
    )
    (if (> diff 0)
      (to-uint diff)
      u0
    )
  )
)

;; Update HDD aggregate
(define-private (update-hdd-aggregate (date uint) (region (string-ascii 50)) (hdd uint) (temp int))
  (let
    (
      (existing (map-get? hdd-aggregates {date: date, region: region}))
    )
    (match existing
      agg
      (map-set hdd-aggregates
        {date: date, region: region}
        {
          total-hdd: (+ (get total-hdd agg) hdd),
          data-points: (+ (get data-points agg) u1),
          avg-temp: (/ (+ (get avg-temp agg) temp) 2)
        }
      )
      (map-set hdd-aggregates
        {date: date, region: region}
        {
          total-hdd: hdd,
          data-points: u1,
          avg-temp: temp
        }
      )
    )
  )
)

;; Track temperature anomaly persistence
(define-private (track-temperature-anomaly (date uint) (region (string-ascii 50)) (temp int) (baseline uint))
  (let
    (
      (baseline-int (to-int baseline))
      (deviation (- baseline-int temp))
      (is-significant (>= (if (< deviation 0) (* deviation -1) deviation) 100))
    )
    (if is-significant
      (map-set anomaly-tracking
        {start-date: date, region: region}
        {
          consecutive-days: u1,
          avg-anomaly: deviation,
          severity: (calculate-severity deviation)
        }
      )
      true
    )
  )
)

;; Calculate anomaly severity (1-5 scale)
(define-private (calculate-severity (deviation int))
  (let
    (
      (abs-dev (if (< deviation 0) (* deviation -1) deviation))
    )
    (if (>= abs-dev 300)
      u5
      (if (>= abs-dev 250)
        u4
        (if (>= abs-dev 200)
          u3
          (if (>= abs-dev 150)
            u2
            u1
          )
        )
      )
    )
  )
)

;; Accumulator function for HDD range calculation
(define-private (accumulate-hdd (date uint) (acc uint))
  acc
)

