;; title: load-sensitivity
;; version: 1.0.0
;; summary: Energy load elasticity model correlating temperature with demand
;; description: Maintains regional load profiles and calculates load-adjusted factors
;;              based on temperature deviations to predict energy demand spikes

;; constants
;;
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-not-authorized (err u201))
(define-constant err-invalid-coefficient (err u202))
(define-constant err-region-not-found (err u203))
(define-constant err-invalid-load (err u204))
(define-constant err-no-historical-data (err u205))

;; Scaling factor for coefficient calculations (10000 = 1.0)
(define-constant coefficient-scale u10000)

;; Maximum reasonable load sensitivity coefficient (5.0)
(define-constant max-coefficient u50000)

;; Minimum historical data points required for coefficient update
(define-constant min-data-points u10)

;; data vars
;;
(define-data-var contract-paused bool false)
(define-data-var global-sensitivity-factor uint u12500) ;; 1.25 default
(define-data-var total-regions uint u0)
(define-data-var last-update-height uint u0)

;; data maps
;;

;; Regional load profile configuration
(define-map regional-profiles
  (string-ascii 50)
  {
    baseline-load: uint,        ;; Normal load in MW
    peak-load: uint,            ;; Historical peak load in MW
    sensitivity-coefficient: uint, ;; Load change per degree (scaled by 10000)
    population: uint,           ;; Population served (thousands)
    last-updated: uint
  }
)

;; Historical consumption patterns
(define-map consumption-history
  { region: (string-ascii 50), date: uint }
  {
    actual-load: uint,
    temperature: int,
    load-factor: uint,          ;; (actual-load / baseline-load) * 10000
    deviation-from-normal: int
  }
)

;; Load-adjusted HDD metrics
(define-map load-adjusted-metrics
  { region: (string-ascii 50), date: uint }
  {
    raw-hdd: uint,
    adjusted-hdd: uint,         ;; HDD * sensitivity-coefficient
    predicted-load: uint,
    confidence-score: uint      ;; 0-10000 scale
  }
)

;; Temperature-load correlation data
(define-map correlation-data
  (string-ascii 50)
  {
    data-points: uint,
    sum-temp: int,
    sum-load: uint,
    sum-temp-load: int,
    correlation-coefficient: int ;; Scaled by 10000, can be negative
  }
)

;; Authorized data updaters
(define-map authorized-updaters principal bool)

;; public functions
;;

;; Initialize contract owner as authorized
(map-set authorized-updaters contract-owner true)

;; Set authorization for data updaters
(define-public (set-updater-authorization (updater principal) (authorized bool))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (map-set authorized-updaters updater authorized))
  )
)

;; Initialize or update a regional profile
(define-public (set-regional-profile 
    (region (string-ascii 50))
    (baseline-load uint)
    (peak-load uint)
    (sensitivity-coefficient uint)
    (population uint))
  (let
    (
      (is-owner (is-eq tx-sender contract-owner))
      (is-authorized (default-to false (map-get? authorized-updaters tx-sender)))
    )
    (asserts! (or is-owner is-authorized) err-not-authorized)
    (asserts! (and (> sensitivity-coefficient u0) (<= sensitivity-coefficient max-coefficient)) err-invalid-coefficient)
    (asserts! (> baseline-load u0) err-invalid-load)
    (asserts! (>= peak-load baseline-load) err-invalid-load)
    
    (map-set regional-profiles region
      {
        baseline-load: baseline-load,
        peak-load: peak-load,
        sensitivity-coefficient: sensitivity-coefficient,
        population: population,
        last-updated: stacks-block-height
      }
    )
    
    (var-set total-regions (+ (var-get total-regions) u1))
    (ok true)
  )
)

;; Record historical consumption data
(define-public (record-consumption 
    (region (string-ascii 50))
    (date uint)
    (actual-load uint)
    (temperature int))
  (let
    (
      (profile (unwrap! (map-get? regional-profiles region) err-region-not-found))
      (baseline (get baseline-load profile))
      (load-factor (/ (* actual-load coefficient-scale) baseline))
      (deviation (- (to-int actual-load) (to-int baseline)))
      (is-authorized (default-to false (map-get? authorized-updaters tx-sender)))
    )
    (asserts! is-authorized err-not-authorized)
    (asserts! (> actual-load u0) err-invalid-load)
    
    ;; Record consumption
    (map-set consumption-history
      { region: region, date: date }
      {
        actual-load: actual-load,
        temperature: temperature,
        load-factor: load-factor,
        deviation-from-normal: deviation
      }
    )
    
    ;; Update correlation data
    (update-correlation-data region temperature actual-load)
    
    (ok true)
  )
)

;; Calculate and store load-adjusted HDD metrics
(define-public (calculate-load-adjusted-hdd
    (region (string-ascii 50))
    (date uint)
    (raw-hdd uint))
  (let
    (
      (profile (unwrap! (map-get? regional-profiles region) err-region-not-found))
      (sensitivity (get sensitivity-coefficient profile))
      (baseline (get baseline-load profile))
      (adjusted-hdd (/ (* raw-hdd sensitivity) coefficient-scale))
      (predicted-load (+ baseline (/ (* adjusted-hdd u1) u10)))
      (confidence (calculate-confidence-score region))
      (is-authorized (default-to false (map-get? authorized-updaters tx-sender)))
    )
    (asserts! is-authorized err-not-authorized)
    
    (map-set load-adjusted-metrics
      { region: region, date: date }
      {
        raw-hdd: raw-hdd,
        adjusted-hdd: adjusted-hdd,
        predicted-load: predicted-load,
        confidence-score: confidence
      }
    )
    
    (var-set last-update-height stacks-block-height)
    (ok predicted-load)
  )
)

;; Update global sensitivity factor
(define-public (set-global-sensitivity (factor uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (and (> factor u0) (<= factor u50000)) err-invalid-coefficient)
    (ok (var-set global-sensitivity-factor factor))
  )
)

;; Pause or unpause the contract
(define-public (set-paused (paused bool))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (var-set contract-paused paused))
  )
)

;; read only functions
;;

;; Get regional profile
(define-read-only (get-regional-profile (region (string-ascii 50)))
  (map-get? regional-profiles region)
)

;; Get historical consumption data
(define-read-only (get-consumption-data (region (string-ascii 50)) (date uint))
  (map-get? consumption-history { region: region, date: date })
)

;; Get load-adjusted metrics
(define-read-only (get-load-adjusted-data (region (string-ascii 50)) (date uint))
  (map-get? load-adjusted-metrics { region: region, date: date })
)

;; Get correlation data for a region
(define-read-only (get-correlation-data (region (string-ascii 50)))
  (map-get? correlation-data region)
)

;; Check if updater is authorized
(define-read-only (is-updater-authorized (updater principal))
  (default-to false (map-get? authorized-updaters updater))
)

;; Get global sensitivity factor
(define-read-only (get-global-sensitivity)
  (ok (var-get global-sensitivity-factor))
)

;; Calculate elasticity for a region
(define-read-only (calculate-elasticity (region (string-ascii 50)) (temp-change int))
  (match (map-get? regional-profiles region)
    profile
    (let
      (
        (sensitivity (get sensitivity-coefficient profile))
        (baseline (get baseline-load profile))
        (abs-temp-change (if (< temp-change 0) (* temp-change -1) temp-change))
        (load-change (/ (* (to-uint abs-temp-change) sensitivity) coefficient-scale))
      )
      (ok load-change)
    )
    err-region-not-found
  )
)

;; private functions
;;

;; Update correlation data
(define-private (update-correlation-data (region (string-ascii 50)) (temperature int) (load uint))
  (let
    (
      (existing (map-get? correlation-data region))
      (load-int (to-int load))
      (temp-load-product (* temperature load-int))
    )
    (match existing
      corr
      (map-set correlation-data region
        {
          data-points: (+ (get data-points corr) u1),
          sum-temp: (+ (get sum-temp corr) temperature),
          sum-load: (+ (get sum-load corr) load),
          sum-temp-load: (+ (get sum-temp-load corr) temp-load-product),
          correlation-coefficient: (get correlation-coefficient corr)
        }
      )
      (map-set correlation-data region
        {
          data-points: u1,
          sum-temp: temperature,
          sum-load: load,
          sum-temp-load: temp-load-product,
          correlation-coefficient: 0
        }
      )
    )
  )
)

;; Calculate confidence score based on available data
(define-private (calculate-confidence-score (region (string-ascii 50)))
  (match (map-get? correlation-data region)
    corr
    (let
      (
        (points (get data-points corr))
      )
      (if (>= points min-data-points)
        (if (>= points u50)
          u10000  ;; 100% confidence
          (/ (* points u10000) u50)  ;; Scaled confidence
        )
        (/ (* points u10000) min-data-points)  ;; Low confidence
      )
    )
    u1000  ;; 10% default confidence
  )
)

