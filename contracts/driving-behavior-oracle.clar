;; driving-behavior-oracle
;; Integration with vehicle telematics for real-time driving behavior analysis
;; Collects, validates, and processes vehicle sensor data to provide risk metrics

;; Error codes
(define-constant ERR_UNAUTHORIZED (err u100))
(define-constant ERR_INVALID_VEHICLE (err u101))
(define-constant ERR_INVALID_DATA (err u102))
(define-constant ERR_VEHICLE_EXISTS (err u103))
(define-constant ERR_VEHICLE_NOT_FOUND (err u104))
(define-constant ERR_DATA_TOO_OLD (err u105))
(define-constant ERR_INVALID_SCORE (err u106))

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant MAX_SPEED u200) ;; km/h
(define-constant MAX_ACCELERATION u50) ;; m/s squared
(define-constant DATA_VALIDITY_PERIOD u144) ;; blocks (~24 hours)
(define-constant MIN_RISK_SCORE u0)
(define-constant MAX_RISK_SCORE u100)

;; Data structures
(define-map vehicles
  principal
  {
    vehicle-id: (string-ascii 20),
    owner: principal,
    registration-block: uint,
    is-active: bool,
    total-data-points: uint
  }
)

(define-map driving-data
  { vehicle-owner: principal, data-id: uint }
  {
    timestamp: uint,
    speed: uint,
    acceleration: int,
    braking-force: uint,
    distance-traveled: uint,
    harsh-events: uint,
    location-hash: (buff 32),
    data-hash: (buff 32)
  }
)

(define-map risk-scores
  principal
  {
    current-score: uint,
    last-updated: uint,
    score-history: (list 10 uint),
    total-evaluations: uint
  }
)

(define-map authorized-oracles
  principal
  bool
)

;; Data variables
(define-data-var data-counter uint u0)
(define-data-var total-vehicles uint u0)
(define-data-var oracle-fee uint u1000000) ;; 1 STX in microSTX

;; Initialize contract owner as authorized oracle
(map-set authorized-oracles CONTRACT_OWNER true)

;; Private functions
(define-private (is-authorized-oracle (oracle principal))
  (default-to false (map-get? authorized-oracles oracle))
)

(define-private (is-valid-speed (speed uint))
  (and (>= speed u0) (<= speed MAX_SPEED))
)

(define-private (is-valid-acceleration (acceleration int))
  (and (>= acceleration -50) (<= acceleration 50))
)

(define-private (calculate-risk-from-data (speed uint) (acceleration int) (braking-force uint) (harsh-events uint))
  (let (
    (speed-risk (if (> speed u120) u30 (if (> speed u80) u15 u5)))
    (accel-risk (if (or (> acceleration 20) (< acceleration -20)) u25 u5))
    (brake-risk (if (> braking-force u80) u20 u5))
    (event-risk (* harsh-events u10))
  )
  (if (< (+ speed-risk accel-risk brake-risk event-risk) MAX_RISK_SCORE)
    (+ speed-risk accel-risk brake-risk event-risk)
    MAX_RISK_SCORE))
)

(define-private (update-risk-score (vehicle-owner principal) (new-data-risk uint))
  (let (
    (current-risk (default-to 
      { current-score: u50, last-updated: u0, score-history: (list u50), total-evaluations: u0 }
      (map-get? risk-scores vehicle-owner)
    ))
    (current-score (get current-score current-risk))
    (weighted-score (/ (+ (* current-score u3) new-data-risk) u4))
    (updated-history (unwrap! (as-max-len? (append (get score-history current-risk) weighted-score) u10) (err u999)))
  )
  (map-set risk-scores vehicle-owner {
    current-score: weighted-score,
    last-updated: block-height,
    score-history: updated-history,
    total-evaluations: (+ (get total-evaluations current-risk) u1)
  })
  (ok weighted-score)
  )
)

;; Public functions

;; Register a new vehicle in the system
(define-public (register-vehicle (vehicle-id (string-ascii 20)))
  (let (
    (vehicle-owner tx-sender)
  )
  (if (is-some (map-get? vehicles vehicle-owner))
    ERR_VEHICLE_EXISTS
    (begin
      (map-set vehicles vehicle-owner {
        vehicle-id: vehicle-id,
        owner: vehicle-owner,
        registration-block: block-height,
        is-active: true,
        total-data-points: u0
      })
      (var-set total-vehicles (+ (var-get total-vehicles) u1))
      (ok true)
    )
  )
  )
)

;; Submit driving data (only authorized oracles)
(define-public (submit-driving-data (vehicle-owner principal) (speed uint) (acceleration int) (braking-force uint) (distance-traveled uint) (harsh-events uint) (location-hash (buff 32)) (data-hash (buff 32)))
  (let (
    (data-id (var-get data-counter))
    (vehicle-info (unwrap! (map-get? vehicles vehicle-owner) ERR_VEHICLE_NOT_FOUND))
  )
  (asserts! (is-authorized-oracle tx-sender) ERR_UNAUTHORIZED)
  (asserts! (get is-active vehicle-info) ERR_INVALID_VEHICLE)
  (asserts! (is-valid-speed speed) ERR_INVALID_DATA)
  (asserts! (is-valid-acceleration acceleration) ERR_INVALID_DATA)
  
  ;; Store the driving data
  (map-set driving-data { vehicle-owner: vehicle-owner, data-id: data-id } {
    timestamp: block-height,
    speed: speed,
    acceleration: acceleration,
    braking-force: braking-force,
    distance-traveled: distance-traveled,
    harsh-events: harsh-events,
    location-hash: location-hash,
    data-hash: data-hash
  })
  
  ;; Update vehicle data counter
  (map-set vehicles vehicle-owner 
    (merge vehicle-info { total-data-points: (+ (get total-data-points vehicle-info) u1) })
  )
  
  ;; Calculate and update risk score
  (let (
    (data-risk (calculate-risk-from-data speed acceleration braking-force harsh-events))
  )
  (try! (update-risk-score vehicle-owner data-risk))
  )
  
  ;; Increment data counter
  (var-set data-counter (+ data-id u1))
  (ok data-id)
  )
)

;; Add authorized oracle (only contract owner)
(define-public (add-authorized-oracle (oracle principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (map-set authorized-oracles oracle true)
    (ok true)
  )
)

;; Remove authorized oracle (only contract owner)
(define-public (remove-authorized-oracle (oracle principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (map-delete authorized-oracles oracle)
    (ok true)
  )
)

;; Deactivate vehicle (vehicle owner only)
(define-public (deactivate-vehicle)
  (let (
    (vehicle-info (unwrap! (map-get? vehicles tx-sender) ERR_VEHICLE_NOT_FOUND))
  )
  (map-set vehicles tx-sender (merge vehicle-info { is-active: false }))
  (ok true)
  )
)

;; Read-only functions

;; Get vehicle information
(define-read-only (get-vehicle-info (vehicle-owner principal))
  (map-get? vehicles vehicle-owner)
)

;; Get driving data by ID
(define-read-only (get-driving-data (vehicle-owner principal) (data-id uint))
  (map-get? driving-data { vehicle-owner: vehicle-owner, data-id: data-id })
)

;; Get current risk score
(define-read-only (get-risk-score (vehicle-owner principal))
  (map-get? risk-scores vehicle-owner)
)

;; Get latest risk score value
(define-read-only (get-current-risk-score (vehicle-owner principal))
  (match (map-get? risk-scores vehicle-owner)
    risk-data (some (get current-score risk-data))
    none
  )
)

;; Check if oracle is authorized
(define-read-only (is-oracle-authorized (oracle principal))
  (is-authorized-oracle oracle)
)

;; Get contract stats
(define-read-only (get-contract-stats)
  {
    total-vehicles: (var-get total-vehicles),
    total-data-points: (var-get data-counter),
    oracle-fee: (var-get oracle-fee)
  }
)

;; Validate data freshness
(define-read-only (is-data-fresh (vehicle-owner principal) (data-id uint))
  (match (map-get? driving-data { vehicle-owner: vehicle-owner, data-id: data-id })
    data-entry (< (- block-height (get timestamp data-entry)) DATA_VALIDITY_PERIOD)
    false
  )
)

