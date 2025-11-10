;; title: demand-spike-payouts
;; version: 1.0.0
;; summary: Payout mechanism for energy demand spike events
;; description: Manages hedge positions, calculates payouts based on load-adjusted HDD thresholds,
;;              and executes automatic settlements when trigger conditions are met

;; constants
;;
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u300))
(define-constant err-not-authorized (err u301))
(define-constant err-insufficient-balance (err u302))
(define-constant err-position-exists (err u303))
(define-constant err-position-not-found (err u304))
(define-constant err-invalid-amount (err u305))
(define-constant err-invalid-band (err u306))
(define-constant err-position-locked (err u307))
(define-constant err-payout-failed (err u308))
(define-constant err-below-threshold (err u309))

;; Payout band thresholds (load-adjusted HDD values)
(define-constant band-1-threshold u500)
(define-constant band-2-threshold u1000)
(define-constant band-3-threshold u1500)
(define-constant band-4-threshold u2000)
(define-constant band-5-threshold u2500)

;; Payout multipliers (scaled by 10000, e.g., 15000 = 1.5x)
(define-constant band-1-multiplier u11000)  ;; 1.1x
(define-constant band-2-multiplier u13000)  ;; 1.3x
(define-constant band-3-multiplier u15000)  ;; 1.5x
(define-constant band-4-multiplier u20000)  ;; 2.0x
(define-constant band-5-multiplier u30000)  ;; 3.0x

;; Position lock period (in blocks)
(define-constant lock-period u144)  ;; ~24 hours

;; data vars
;;
(define-data-var contract-paused bool false)
(define-data-var total-positions uint u0)
(define-data-var total-payouts-executed uint u0)
(define-data-var total-liquidity-pool uint u0)
(define-data-var position-counter uint u0)

;; data maps
;;

;; Hedge positions by participant
(define-map participant-positions
  { participant: principal, position-id: uint }
  {
    stake-amount: uint,
    region: (string-ascii 50),
    entry-date: uint,
    target-band: uint,
    status: (string-ascii 20),  ;; "active", "claimed", "expired"
    lock-height: uint
  }
)

;; Position stakes tracking
(define-map position-stakes
  principal
  {
    total-staked: uint,
    active-positions: uint,
    total-claimed: uint
  }
)

;; Payout bands configuration
(define-map payout-bands
  uint
  {
    threshold: uint,
    multiplier: uint,
    total-triggered: uint
  }
)

;; Regional exposure tracking
(define-map regional-exposure
  (string-ascii 50)
  {
    total-staked: uint,
    active-positions: uint,
    available-liquidity: uint
  }
)

;; Payout history
(define-map payout-history
  { participant: principal, payout-id: uint }
  {
    amount: uint,
    band-triggered: uint,
    region: (string-ascii 50),
    execution-date: uint,
    load-adjusted-hdd: uint
  }
)

;; Liquidity providers
(define-map liquidity-providers
  principal
  {
    provided-amount: uint,
    share-percentage: uint,
    rewards-earned: uint
  }
)

;; public functions
;;

;; Initialize payout bands
(map-set payout-bands u1 { threshold: band-1-threshold, multiplier: band-1-multiplier, total-triggered: u0 })
(map-set payout-bands u2 { threshold: band-2-threshold, multiplier: band-2-multiplier, total-triggered: u0 })
(map-set payout-bands u3 { threshold: band-3-threshold, multiplier: band-3-multiplier, total-triggered: u0 })
(map-set payout-bands u4 { threshold: band-4-threshold, multiplier: band-4-multiplier, total-triggered: u0 })
(map-set payout-bands u5 { threshold: band-5-threshold, multiplier: band-5-multiplier, total-triggered: u0 })

;; Create a hedge position
(define-public (create-position (region (string-ascii 50)) (target-band uint) (stake-amount uint))
  (let
    (
      (position-id (+ (var-get position-counter) u1))
      (participant tx-sender)
      (current-height stacks-block-height)
    )
    (asserts! (not (var-get contract-paused)) (err u999))
    (asserts! (> stake-amount u0) err-invalid-amount)
    (asserts! (and (>= target-band u1) (<= target-band u5)) err-invalid-band)
    
    ;; Create position
    (map-set participant-positions
      { participant: participant, position-id: position-id }
      {
        stake-amount: stake-amount,
        region: region,
        entry-date: current-height,
        target-band: target-band,
        status: "active",
        lock-height: (+ current-height lock-period)
      }
    )
    
    ;; Update participant stakes
    (update-participant-stakes participant stake-amount true)
    
    ;; Update regional exposure
    (update-regional-exposure region stake-amount true)
    
    ;; Update counters
    (var-set position-counter position-id)
    (var-set total-positions (+ (var-get total-positions) u1))
    
    (ok position-id)
  )
)

;; Execute payout when trigger conditions are met
(define-public (execute-payout 
    (participant principal) 
    (position-id uint) 
    (load-adjusted-hdd uint))
  (let
    (
      (position (unwrap! (map-get? participant-positions { participant: participant, position-id: position-id }) err-position-not-found))
      (target-band (get target-band position))
      (stake-amount (get stake-amount position))
      (band-config (unwrap! (map-get? payout-bands target-band) err-invalid-band))
      (threshold (get threshold band-config))
      (multiplier (get multiplier band-config))
      (payout-amount (/ (* stake-amount multiplier) u10000))
      (current-height stacks-block-height)
    )
    (asserts! (not (var-get contract-paused)) (err u999))
    (asserts! (is-eq (get status position) "active") err-position-locked)
    (asserts! (>= load-adjusted-hdd threshold) err-below-threshold)
    (asserts! (>= (var-get total-liquidity-pool) payout-amount) err-insufficient-balance)
    
    ;; Update position status
    (map-set participant-positions
      { participant: participant, position-id: position-id }
      (merge position { status: "claimed" })
    )
    
    ;; Record payout
    (map-set payout-history
      { participant: participant, payout-id: position-id }
      {
        amount: payout-amount,
        band-triggered: target-band,
        region: (get region position),
        execution-date: current-height,
        load-adjusted-hdd: load-adjusted-hdd
      }
    )
    
    ;; Update liquidity pool
    (var-set total-liquidity-pool (- (var-get total-liquidity-pool) payout-amount))
    
    ;; Update counters and stats
    (var-set total-payouts-executed (+ (var-get total-payouts-executed) u1))
    (update-participant-stakes participant payout-amount false)
    
    ;; Update band statistics
    (map-set payout-bands target-band
      (merge band-config { total-triggered: (+ (get total-triggered band-config) u1) })
    )
    
    (ok payout-amount)
  )
)

;; Close position (before payout)
(define-public (close-position (position-id uint))
  (let
    (
      (participant tx-sender)
      (position (unwrap! (map-get? participant-positions { participant: participant, position-id: position-id }) err-position-not-found))
      (stake-amount (get stake-amount position))
      (current-height stacks-block-height)
    )
    (asserts! (is-eq (get status position) "active") err-position-locked)
    (asserts! (>= current-height (get lock-height position)) err-position-locked)
    
    ;; Update position status
    (map-set participant-positions
      { participant: participant, position-id: position-id }
      (merge position { status: "expired" })
    )
    
    ;; Update stakes
    (update-participant-stakes participant stake-amount false)
    (update-regional-exposure (get region position) stake-amount false)
    
    (ok stake-amount)
  )
)

;; Add liquidity to the pool
(define-public (add-liquidity (amount uint))
  (let
    (
      (provider tx-sender)
      (existing (map-get? liquidity-providers provider))
    )
    (asserts! (> amount u0) err-invalid-amount)
    
    (match existing
      lp
      (map-set liquidity-providers provider
        {
          provided-amount: (+ (get provided-amount lp) amount),
          share-percentage: (get share-percentage lp),
          rewards-earned: (get rewards-earned lp)
        }
      )
      (map-set liquidity-providers provider
        {
          provided-amount: amount,
          share-percentage: u0,
          rewards-earned: u0
        }
      )
    )
    
    (var-set total-liquidity-pool (+ (var-get total-liquidity-pool) amount))
    (ok true)
  )
)

;; read only functions
;;

;; Get position details
(define-read-only (get-position (participant principal) (position-id uint))
  (map-get? participant-positions { participant: participant, position-id: position-id })
)

;; Get participant stakes
(define-read-only (get-participant-stakes (participant principal))
  (map-get? position-stakes participant)
)

;; Get payout band configuration
(define-read-only (get-payout-band (band-id uint))
  (map-get? payout-bands band-id)
)

;; Get regional exposure
(define-read-only (get-regional-exposure (region (string-ascii 50)))
  (map-get? regional-exposure region)
)

;; Get payout history
(define-read-only (get-payout-history (participant principal) (payout-id uint))
  (map-get? payout-history { participant: participant, payout-id: payout-id })
)

;; Get liquidity pool status
(define-read-only (get-liquidity-pool-status)
  (ok {
    total-liquidity: (var-get total-liquidity-pool),
    total-positions: (var-get total-positions),
    total-payouts: (var-get total-payouts-executed)
  })
)

;; Calculate potential payout
(define-read-only (calculate-potential-payout (stake-amount uint) (band-id uint))
  (match (map-get? payout-bands band-id)
    band
    (ok (/ (* stake-amount (get multiplier band)) u10000))
    err-invalid-band
  )
)

;; private functions
;;

;; Update participant stakes
(define-private (update-participant-stakes (participant principal) (amount uint) (is-increase bool))
  (let
    (
      (existing (map-get? position-stakes participant))
    )
    (match existing
      stakes
      (if is-increase
        (map-set position-stakes participant
          {
            total-staked: (+ (get total-staked stakes) amount),
            active-positions: (+ (get active-positions stakes) u1),
            total-claimed: (get total-claimed stakes)
          }
        )
        (map-set position-stakes participant
          {
            total-staked: (- (get total-staked stakes) amount),
            active-positions: (- (get active-positions stakes) u1),
            total-claimed: (+ (get total-claimed stakes) amount)
          }
        )
      )
      (map-set position-stakes participant
        {
          total-staked: amount,
          active-positions: u1,
          total-claimed: u0
        }
      )
    )
  )
)

;; Update regional exposure
(define-private (update-regional-exposure (region (string-ascii 50)) (amount uint) (is-increase bool))
  (let
    (
      (existing (map-get? regional-exposure region))
    )
    (match existing
      exp
      (if is-increase
        (map-set regional-exposure region
          {
            total-staked: (+ (get total-staked exp) amount),
            active-positions: (+ (get active-positions exp) u1),
            available-liquidity: (get available-liquidity exp)
          }
        )
        (map-set regional-exposure region
          {
            total-staked: (- (get total-staked exp) amount),
            active-positions: (- (get active-positions exp) u1),
            available-liquidity: (get available-liquidity exp)
          }
        )
      )
      (map-set regional-exposure region
        {
          total-staked: amount,
          active-positions: u1,
          available-liquidity: u0
        }
      )
    )
  )
)

