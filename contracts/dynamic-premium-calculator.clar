;; dynamic-premium-calculator
;; AI-powered risk assessment and dynamic premium adjustment based on driving patterns
;; Calculates insurance premiums based on real-time risk data and historical patterns

;; Error codes
(define-constant ERR_UNAUTHORIZED (err u200))
(define-constant ERR_POLICY_NOT_FOUND (err u201))
(define-constant ERR_INVALID_PREMIUM (err u202))
(define-constant ERR_POLICY_EXISTS (err u203))
(define-constant ERR_INSUFFICIENT_PAYMENT (err u204))
(define-constant ERR_POLICY_EXPIRED (err u205))
(define-constant ERR_INVALID_RISK_SCORE (err u206))
(define-constant ERR_CALCULATION_ERROR (err u207))

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant BASE_PREMIUM u10000000) ;; 10 STX in microSTX
(define-constant MIN_PREMIUM u5000000)   ;; 5 STX minimum
(define-constant MAX_PREMIUM u50000000)  ;; 50 STX maximum
(define-constant POLICY_DURATION u4320)  ;; 30 days in blocks
(define-constant RISK_MULTIPLIER_BASE u100)
(define-constant SAFE_DRIVER_DISCOUNT u20) ;; 20% discount
(define-constant HIGH_RISK_SURCHARGE u50)  ;; 50% surcharge

;; Premium calculation factors
(define-constant EXCELLENT_RISK_THRESHOLD u10)
(define-constant GOOD_RISK_THRESHOLD u25)
(define-constant AVERAGE_RISK_THRESHOLD u50)
(define-constant POOR_RISK_THRESHOLD u75)

;; Data structures
(define-map insurance-policies
  principal
  {
    policy-id: (string-ascii 20),
    vehicle-owner: principal,
    current-premium: uint,
    base-premium: uint,
    risk-multiplier: uint,
    policy-start: uint,
    policy-end: uint,
    is-active: bool,
    total-payments: uint,
    claim-count: uint,
    last-updated: uint
  }
)

(define-map premium-history
  { policy-owner: principal, calculation-id: uint }
  {
    timestamp: uint,
    risk-score: uint,
    calculated-premium: uint,
    factors: {
      base-rate: uint,
      risk-adjustment: uint,
      loyalty-discount: uint,
      claim-history-impact: uint
    },
    adjustments: (list 5 { factor: (string-ascii 20), amount: int })
  }
)

(define-map authorized-calculators
  principal
  bool
)

(define-map policy-adjustments
  principal
  {
    seasonal-factor: uint,
    mileage-factor: uint,
    location-factor: uint,
    vehicle-type-factor: uint
  }
)

;; Data variables
(define-data-var calculation-counter uint u0)
(define-data-var total-policies uint u0)
(define-data-var total-premiums-collected uint u0)
(define-data-var base-rate-adjustment uint u100) ;; Percentage multiplier

;; Initialize contract owner as authorized calculator
(map-set authorized-calculators CONTRACT_OWNER true)

;; Private functions
(define-private (is-authorized-calculator (calculator principal))
  (default-to false (map-get? authorized-calculators calculator))
)

(define-private (calculate-risk-multiplier (risk-score uint))
  (if (<= risk-score EXCELLENT_RISK_THRESHOLD) 
    (- u100 SAFE_DRIVER_DISCOUNT)
    (if (<= risk-score GOOD_RISK_THRESHOLD)
      u90
      (if (<= risk-score AVERAGE_RISK_THRESHOLD)
        u100
        (if (<= risk-score POOR_RISK_THRESHOLD)
          u130
          (+ u100 HIGH_RISK_SURCHARGE)))))
)

(define-private (apply-loyalty-discount (policy-age uint) (premium uint))
  (let (
    (discount-factor (if (< (/ policy-age u720) u15) (/ policy-age u720) u15)) ;; Max 15% discount after 5 days
  )
  (- premium (/ (* premium discount-factor) u100)))
)

(define-private (apply-claim-history-adjustment (claim-count uint) (premium uint))
  (let (
    (surcharge-factor (* claim-count u10)) ;; 10% per claim
  )
  (+ premium (/ (* premium surcharge-factor) u100)))
)

(define-private (calculate-base-premium (risk-score uint) (adjustments (optional { seasonal-factor: uint, mileage-factor: uint, location-factor: uint, vehicle-type-factor: uint })))
  (let (
    (risk-multiplier (calculate-risk-multiplier risk-score))
    (adjusted-base (/ (* BASE_PREMIUM (var-get base-rate-adjustment)) u100))
    (risk-adjusted-premium (/ (* adjusted-base risk-multiplier) u100))
    (final-adjustments (default-to { seasonal-factor: u100, mileage-factor: u100, location-factor: u100, vehicle-type-factor: u100 } adjustments))
  )
  (let (
    (seasonal-adjusted (/ (* risk-adjusted-premium (get seasonal-factor final-adjustments)) u100))
    (mileage-adjusted (/ (* seasonal-adjusted (get mileage-factor final-adjustments)) u100))
    (location-adjusted (/ (* mileage-adjusted (get location-factor final-adjustments)) u100))
    (vehicle-adjusted (/ (* location-adjusted (get vehicle-type-factor final-adjustments)) u100))
  )
  (if (> vehicle-adjusted MIN_PREMIUM)
    (if (< vehicle-adjusted MAX_PREMIUM) vehicle-adjusted MAX_PREMIUM)
    MIN_PREMIUM)))
)

;; Public functions

;; Create new insurance policy
(define-public (create-policy (policy-id (string-ascii 20)) (initial-risk-score uint))
  (let (
    (policy-owner tx-sender)
    (calculated-premium (calculate-base-premium initial-risk-score none))
  )
  (asserts! (is-none (map-get? insurance-policies policy-owner)) ERR_POLICY_EXISTS)
  (asserts! (and (>= initial-risk-score u0) (<= initial-risk-score u100)) ERR_INVALID_RISK_SCORE)
  
  (map-set insurance-policies policy-owner {
    policy-id: policy-id,
    vehicle-owner: policy-owner,
    current-premium: calculated-premium,
    base-premium: BASE_PREMIUM,
    risk-multiplier: (calculate-risk-multiplier initial-risk-score),
    policy-start: block-height,
    policy-end: (+ block-height POLICY_DURATION),
    is-active: true,
    total-payments: u0,
    claim-count: u0,
    last-updated: block-height
  })
  
  (var-set total-policies (+ (var-get total-policies) u1))
  (ok calculated-premium)
  )
)

;; Calculate new premium based on updated risk score
(define-public (calculate-premium (policy-owner principal) (new-risk-score uint))
  (let (
    (policy (unwrap! (map-get? insurance-policies policy-owner) ERR_POLICY_NOT_FOUND))
    (calculation-id (var-get calculation-counter))
    (adjustments (map-get? policy-adjustments policy-owner))
    (calculated-premium (calculate-base-premium new-risk-score adjustments))
    (policy-age (- block-height (get policy-start policy)))
    (loyalty-adjusted (apply-loyalty-discount policy-age calculated-premium))
    (claim-adjusted (apply-claim-history-adjustment (get claim-count policy) loyalty-adjusted))
  )
  (asserts! (is-authorized-calculator tx-sender) ERR_UNAUTHORIZED)
  (asserts! (get is-active policy) ERR_POLICY_EXPIRED)
  (asserts! (and (>= new-risk-score u0) (<= new-risk-score u100)) ERR_INVALID_RISK_SCORE)
  
  ;; Store calculation history
  (map-set premium-history { policy-owner: policy-owner, calculation-id: calculation-id } {
    timestamp: block-height,
    risk-score: new-risk-score,
    calculated-premium: claim-adjusted,
    factors: {
      base-rate: BASE_PREMIUM,
      risk-adjustment: (calculate-risk-multiplier new-risk-score),
      loyalty-discount: (/ (* loyalty-adjusted u100) calculated-premium),
      claim-history-impact: (get claim-count policy)
    },
    adjustments: (list 
      { factor: "risk", amount: (- (to-int (calculate-risk-multiplier new-risk-score)) 100) }
      { factor: "loyalty", amount: (- (to-int loyalty-adjusted) (to-int calculated-premium)) }
      { factor: "claims", amount: (- (to-int claim-adjusted) (to-int loyalty-adjusted)) }
    )
  })
  
  ;; Update policy with new premium
  (map-set insurance-policies policy-owner 
    (merge policy {
      current-premium: claim-adjusted,
      risk-multiplier: (calculate-risk-multiplier new-risk-score),
      last-updated: block-height
    })
  )
  
  (var-set calculation-counter (+ calculation-id u1))
  (ok claim-adjusted)
  )
)

;; Pay premium
(define-public (pay-premium (amount uint))
  (let (
    (policy (unwrap! (map-get? insurance-policies tx-sender) ERR_POLICY_NOT_FOUND))
  )
  (asserts! (>= amount (get current-premium policy)) ERR_INSUFFICIENT_PAYMENT)
  (asserts! (get is-active policy) ERR_POLICY_EXPIRED)
  
  ;; Update payment tracking
  (map-set insurance-policies tx-sender 
    (merge policy {
      total-payments: (+ (get total-payments policy) amount),
      policy-end: (+ (get policy-end policy) POLICY_DURATION)
    })
  )
  
  (var-set total-premiums-collected (+ (var-get total-premiums-collected) amount))
  (ok true)
  )
)

;; Record claim (affects future premiums)
(define-public (record-claim (policy-owner principal))
  (let (
    (policy (unwrap! (map-get? insurance-policies policy-owner) ERR_POLICY_NOT_FOUND))
  )
  (asserts! (is-authorized-calculator tx-sender) ERR_UNAUTHORIZED)
  (asserts! (get is-active policy) ERR_POLICY_EXPIRED)
  
  (map-set insurance-policies policy-owner 
    (merge policy { claim-count: (+ (get claim-count policy) u1) })
  )
  (ok true)
  )
)

;; Set policy adjustments
(define-public (set-policy-adjustments (policy-owner principal) (seasonal-factor uint) (mileage-factor uint) (location-factor uint) (vehicle-type-factor uint))
  (begin
    (asserts! (is-authorized-calculator tx-sender) ERR_UNAUTHORIZED)
    (map-set policy-adjustments policy-owner {
      seasonal-factor: seasonal-factor,
      mileage-factor: mileage-factor,
      location-factor: location-factor,
      vehicle-type-factor: vehicle-type-factor
    })
    (ok true)
  )
)

;; Add authorized calculator
(define-public (add-authorized-calculator (calculator principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (map-set authorized-calculators calculator true)
    (ok true)
  )
)

;; Remove authorized calculator
(define-public (remove-authorized-calculator (calculator principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (map-delete authorized-calculators calculator)
    (ok true)
  )
)

;; Deactivate policy
(define-public (deactivate-policy)
  (let (
    (policy (unwrap! (map-get? insurance-policies tx-sender) ERR_POLICY_NOT_FOUND))
  )
  (map-set insurance-policies tx-sender (merge policy { is-active: false }))
  (ok true)
  )
)

;; Read-only functions

;; Get policy information
(define-read-only (get-policy-info (policy-owner principal))
  (map-get? insurance-policies policy-owner)
)

;; Get premium calculation history
(define-read-only (get-calculation-history (policy-owner principal) (calculation-id uint))
  (map-get? premium-history { policy-owner: policy-owner, calculation-id: calculation-id })
)

;; Get current premium for a risk score
(define-read-only (estimate-premium (risk-score uint) (policy-owner principal))
  (let (
    (adjustments (map-get? policy-adjustments policy-owner))
  )
  (calculate-base-premium risk-score adjustments))
)

;; Check if calculator is authorized
(define-read-only (is-calculator-authorized (calculator principal))
  (is-authorized-calculator calculator)
)

;; Get contract statistics
(define-read-only (get-contract-stats)
  {
    total-policies: (var-get total-policies),
    total-calculations: (var-get calculation-counter),
    total-premiums-collected: (var-get total-premiums-collected),
    base-rate-adjustment: (var-get base-rate-adjustment)
  }
)

;; Get policy adjustments
(define-read-only (get-policy-adjustments (policy-owner principal))
  (map-get? policy-adjustments policy-owner)
)

;; Check policy status
(define-read-only (is-policy-active (policy-owner principal))
  (match (map-get? insurance-policies policy-owner)
    policy (and (get is-active policy) (> (get policy-end policy) block-height))
    false
  )
)

