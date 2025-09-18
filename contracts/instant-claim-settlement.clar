;; instant-claim-settlement
;; Automated claim processing using accident data from vehicle sensors and traffic cameras
;; Provides instant settlement for verified claims based on sensor data and damage assessment

;; Error codes
(define-constant ERR_UNAUTHORIZED (err u300))
(define-constant ERR_CLAIM_NOT_FOUND (err u301))
(define-constant ERR_INVALID_CLAIM (err u302))
(define-constant ERR_CLAIM_EXISTS (err u303))
(define-constant ERR_INSUFFICIENT_FUNDS (err u304))
(define-constant ERR_CLAIM_EXPIRED (err u305))
(define-constant ERR_INVALID_DAMAGE_AMOUNT (err u306))
(define-constant ERR_VERIFICATION_FAILED (err u307))
(define-constant ERR_CLAIM_ALREADY_SETTLED (err u308))

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant MAX_CLAIM_AMOUNT u100000000) ;; 100 STX in microSTX
(define-constant MIN_CLAIM_AMOUNT u1000000)   ;; 1 STX minimum
(define-constant CLAIM_VALIDITY_PERIOD u1440) ;; 10 days in blocks
(define-constant AUTO_SETTLEMENT_THRESHOLD u20000000) ;; 20 STX for automatic settlement
(define-constant VERIFICATION_REQUIRED_THRESHOLD u50000000) ;; 50 STX requires manual verification

;; Claim status constants
(define-constant STATUS_PENDING u0)
(define-constant STATUS_VERIFIED u1)
(define-constant STATUS_APPROVED u2)
(define-constant STATUS_SETTLED u3)
(define-constant STATUS_REJECTED u4)
(define-constant STATUS_EXPIRED u5)

;; Damage severity levels
(define-constant DAMAGE_MINOR u1)
(define-constant DAMAGE_MODERATE u2)
(define-constant DAMAGE_MAJOR u3)
(define-constant DAMAGE_TOTAL u4)

;; Data structures
(define-map insurance-claims
  uint
  {
    claim-id: uint,
    claimant: principal,
    incident-timestamp: uint,
    claim-timestamp: uint,
    incident-location: (buff 32),
    damage-assessment: {
      severity-level: uint,
      estimated-cost: uint,
      damage-photos-hash: (buff 32),
      repair-estimate-hash: (buff 32)
    },
    sensor-data: {
      impact-force: uint,
      speed-at-impact: uint,
      airbag-deployment: bool,
      brake-activation: bool,
      data-hash: (buff 32)
    },
    claim-amount: uint,
    status: uint,
    settlement-amount: uint,
    verifier: (optional principal),
    settlement-timestamp: (optional uint),
    rejection-reason: (optional (string-ascii 200))
  }
)

(define-map traffic-camera-evidence
  uint ;; claim-id
  {
    camera-id: (string-ascii 20),
    footage-hash: (buff 32),
    timestamp: uint,
    verified: bool,
    verifier: principal
  }
)

(define-map authorized-assessors
  principal
  {
    is-authorized: bool,
    specializations: (list 5 (string-ascii 20)),
    total-assessments: uint,
    accuracy-rating: uint
  }
)

(define-map claim-appeal-requests
  uint ;; claim-id
  {
    appeal-timestamp: uint,
    appellant: principal,
    reason: (string-ascii 500),
    additional-evidence: (buff 32),
    status: uint,
    reviewer: (optional principal)
  }
)

(define-map settlement-fund
  uint ;; fund-id
  {
    total-balance: uint,
    reserved-amount: uint,
    available-balance: uint,
    last-updated: uint
  }
)

;; Data variables
(define-data-var claim-counter uint u0)
(define-data-var total-claims-processed uint u0)
(define-data-var total-amount-settled uint u0)
(define-data-var fund-balance uint u0)
(define-data-var settlement-fee-rate uint u2) ;; 2% fee

;; Initialize settlement fund with zero values
;; (Settlement fund will be initialized when first funds are added)

;; Initialize contract owner as authorized assessor
(map-set authorized-assessors CONTRACT_OWNER {
  is-authorized: true,
  specializations: (list "general" "collision" "theft"),
  total-assessments: u0,
  accuracy-rating: u100
})

;; Private functions
(define-private (is-authorized-assessor (assessor principal))
  (match (map-get? authorized-assessors assessor)
    assessor-info (get is-authorized assessor-info)
    false
  )
)

(define-private (calculate-settlement-amount (claim-amount uint) (damage-level uint))
  (let (
    (base-settlement (if (is-eq damage-level DAMAGE_MINOR)
      (/ (* claim-amount u60) u100)
      (if (is-eq damage-level DAMAGE_MODERATE)
        (/ (* claim-amount u75) u100)
        (if (is-eq damage-level DAMAGE_MAJOR)
          (/ (* claim-amount u90) u100)
          (if (is-eq damage-level DAMAGE_TOTAL)
            (/ (* claim-amount u95) u100)
            (/ claim-amount u2))))))
    (settlement-fee (/ (* base-settlement (var-get settlement-fee-rate)) u100))
  )
  (- base-settlement settlement-fee))
)

(define-private (validate-sensor-data (impact-force uint) (speed uint))
  (and 
    (<= impact-force u1000) ;; Max reasonable impact force
    (<= speed u300)         ;; Max reasonable speed km/h
    (> impact-force u0)     ;; Must have some impact
  )
)

(define-private (auto-assess-claim (claim-amount uint) (damage-level uint) (sensor-verified bool))
  (and
    (<= claim-amount AUTO_SETTLEMENT_THRESHOLD)
    sensor-verified
    (or (is-eq damage-level DAMAGE_MINOR) (is-eq damage-level DAMAGE_MODERATE))
  )
)

(define-private (reserve-settlement-funds (amount uint))
  (let (
    (current-fund (unwrap! (map-get? settlement-fund u0) (err u999)))
    (new-reserved (+ (get reserved-amount current-fund) amount))
    (new-available (- (get available-balance current-fund) amount))
  )
  (if (>= (get available-balance current-fund) amount)
    (begin
      (map-set settlement-fund u0 
        (merge current-fund {
          reserved-amount: new-reserved,
          available-balance: new-available,
          last-updated: block-height
        })
      )
      (ok true)
    )
    (err u999)
  ))
)

;; Public functions

;; File a new insurance claim
(define-public (file-claim (incident-timestamp uint) (incident-location (buff 32)) (severity-level uint) (estimated-cost uint) (damage-photos-hash (buff 32)) (repair-estimate-hash (buff 32)) (impact-force uint) (speed-at-impact uint) (airbag-deployment bool) (brake-activation bool) (sensor-data-hash (buff 32)) (claim-amount uint))
  (let (
    (claim-id (var-get claim-counter))
    (claimant tx-sender)
  )
  (asserts! (and (>= claim-amount MIN_CLAIM_AMOUNT) (<= claim-amount MAX_CLAIM_AMOUNT)) ERR_INVALID_DAMAGE_AMOUNT)
  (asserts! (validate-sensor-data impact-force speed-at-impact) ERR_INVALID_CLAIM)
  (asserts! (and (>= severity-level DAMAGE_MINOR) (<= severity-level DAMAGE_TOTAL)) ERR_INVALID_CLAIM)
  
  ;; Store the claim
  (map-set insurance-claims claim-id {
    claim-id: claim-id,
    claimant: claimant,
    incident-timestamp: incident-timestamp,
    claim-timestamp: block-height,
    incident-location: incident-location,
    damage-assessment: {
      severity-level: severity-level,
      estimated-cost: estimated-cost,
      damage-photos-hash: damage-photos-hash,
      repair-estimate-hash: repair-estimate-hash
    },
    sensor-data: {
      impact-force: impact-force,
      speed-at-impact: speed-at-impact,
      airbag-deployment: airbag-deployment,
      brake-activation: brake-activation,
      data-hash: sensor-data-hash
    },
    claim-amount: claim-amount,
    status: STATUS_PENDING,
    settlement-amount: u0,
    verifier: none,
    settlement-timestamp: none,
    rejection-reason: none
  })
  
  ;; Reserve funds if auto-settlement eligible
  (if (auto-assess-claim claim-amount severity-level true)
    (let (
      (settlement-amount (calculate-settlement-amount claim-amount severity-level))
    )
    (try! (reserve-settlement-funds settlement-amount))
    )
    true ;; Manual verification required
  )
  
  (var-set claim-counter (+ claim-id u1))
  (ok claim-id)
  ))

;; Submit traffic camera evidence
(define-public (submit-camera-evidence (claim-id uint) (camera-id (string-ascii 20)) (footage-hash (buff 32)) (evidence-timestamp uint))
  (let (
    (claim (unwrap! (map-get? insurance-claims claim-id) ERR_CLAIM_NOT_FOUND))
  )
  (asserts! (is-authorized-assessor tx-sender) ERR_UNAUTHORIZED)
  (asserts! (not (is-eq (get status claim) STATUS_SETTLED)) ERR_CLAIM_ALREADY_SETTLED)
  
  (map-set traffic-camera-evidence claim-id {
    camera-id: camera-id,
    footage-hash: footage-hash,
    timestamp: evidence-timestamp,
    verified: false,
    verifier: tx-sender
  })
  (ok true)
  )
)

;; Verify and approve claim (authorized assessors only)
(define-public (verify-claim (claim-id uint) (approved bool) (settlement-amount uint))
  (let (
    (claim (unwrap! (map-get? insurance-claims claim-id) ERR_CLAIM_NOT_FOUND))
    (assessor-info (unwrap! (map-get? authorized-assessors tx-sender) ERR_UNAUTHORIZED))
  )
  (asserts! (get is-authorized assessor-info) ERR_UNAUTHORIZED)
  (asserts! (is-eq (get status claim) STATUS_PENDING) ERR_INVALID_CLAIM)
  (asserts! (<= settlement-amount (get claim-amount claim)) ERR_INVALID_DAMAGE_AMOUNT)
  
  (if approved
    (begin
      ;; Update claim status to approved
      (map-set insurance-claims claim-id 
        (merge claim {
          status: STATUS_APPROVED,
          settlement-amount: settlement-amount,
          verifier: (some tx-sender)
        })
      )
      ;; Reserve settlement funds
      (try! (reserve-settlement-funds settlement-amount))
    )
    ;; Reject the claim
    (map-set insurance-claims claim-id 
      (merge claim {
        status: STATUS_REJECTED,
        verifier: (some tx-sender),
        rejection-reason: (some "Verification failed - insufficient evidence")
      })
    )
  )
  
  ;; Update assessor statistics
  (map-set authorized-assessors tx-sender 
    (merge assessor-info { total-assessments: (+ (get total-assessments assessor-info) u1) })
  )
  
  (ok approved)
  )
)

;; Process automatic settlement for eligible claims
(define-public (process-auto-settlement (claim-id uint))
  (let (
    (claim (unwrap! (map-get? insurance-claims claim-id) ERR_CLAIM_NOT_FOUND))
    (damage-level (get severity-level (get damage-assessment claim)))
    (claim-amount (get claim-amount claim))
  )
  (asserts! (is-authorized-assessor tx-sender) ERR_UNAUTHORIZED)
  (asserts! (is-eq (get status claim) STATUS_PENDING) ERR_INVALID_CLAIM)
  (asserts! (auto-assess-claim claim-amount damage-level true) ERR_VERIFICATION_FAILED)
  
  (let (
    (settlement-amount (calculate-settlement-amount claim-amount damage-level))
  )
  ;; Execute the settlement
  (try! (stx-transfer? settlement-amount (as-contract tx-sender) (get claimant claim)))
  
  ;; Update claim status
  (map-set insurance-claims claim-id 
    (merge claim {
      status: STATUS_SETTLED,
      settlement-amount: settlement-amount,
      verifier: (some tx-sender),
      settlement-timestamp: (some block-height)
    })
  )
  
  ;; Update statistics
  (var-set total-claims-processed (+ (var-get total-claims-processed) u1))
  (var-set total-amount-settled (+ (var-get total-amount-settled) settlement-amount))
  
  (ok settlement-amount)
  )
  )
)

;; Execute manual settlement for approved claims
(define-public (execute-settlement (claim-id uint))
  (let (
    (claim (unwrap! (map-get? insurance-claims claim-id) ERR_CLAIM_NOT_FOUND))
    (settlement-amount (get settlement-amount claim))
  )
  (asserts! (is-authorized-assessor tx-sender) ERR_UNAUTHORIZED)
  (asserts! (is-eq (get status claim) STATUS_APPROVED) ERR_INVALID_CLAIM)
  (asserts! (> settlement-amount u0) ERR_INVALID_DAMAGE_AMOUNT)
  
  ;; Execute the settlement
  (try! (stx-transfer? settlement-amount (as-contract tx-sender) (get claimant claim)))
  
  ;; Update claim status
  (map-set insurance-claims claim-id 
    (merge claim {
      status: STATUS_SETTLED,
      settlement-timestamp: (some block-height)
    })
  )
  
  ;; Update statistics
  (var-set total-claims-processed (+ (var-get total-claims-processed) u1))
  (var-set total-amount-settled (+ (var-get total-amount-settled) settlement-amount))
  
  (ok settlement-amount)
  )
)

;; Add funds to settlement pool
(define-public (add-settlement-funds (amount uint))
  (let (
    (current-fund (default-to 
      { total-balance: u0, reserved-amount: u0, available-balance: u0, last-updated: u0 }
      (map-get? settlement-fund u0)
    ))
  )
  (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
  
  (map-set settlement-fund u0 
    (merge current-fund {
      total-balance: (+ (get total-balance current-fund) amount),
      available-balance: (+ (get available-balance current-fund) amount),
      last-updated: block-height
    })
  )
  
  (var-set fund-balance (+ (var-get fund-balance) amount))
  (ok true)
  )
)

;; Add authorized assessor (contract owner only)
(define-public (add-authorized-assessor (assessor principal) (specializations (list 5 (string-ascii 20))))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (map-set authorized-assessors assessor {
      is-authorized: true,
      specializations: specializations,
      total-assessments: u0,
      accuracy-rating: u100
    })
    (ok true)
  )
)

;; Remove authorized assessor
(define-public (remove-authorized-assessor (assessor principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (map-delete authorized-assessors assessor)
    (ok true)
  )
)

;; Read-only functions

;; Get claim information
(define-read-only (get-claim-info (claim-id uint))
  (map-get? insurance-claims claim-id)
)

;; Get traffic camera evidence
(define-read-only (get-camera-evidence (claim-id uint))
  (map-get? traffic-camera-evidence claim-id)
)

;; Check if assessor is authorized
(define-read-only (is-assessor-authorized (assessor principal))
  (is-authorized-assessor assessor)
)

;; Get assessor information
(define-read-only (get-assessor-info (assessor principal))
  (map-get? authorized-assessors assessor)
)

;; Get settlement fund status
(define-read-only (get-fund-status)
  (map-get? settlement-fund u0)
)

;; Get contract statistics
(define-read-only (get-contract-stats)
  {
    total-claims: (var-get claim-counter),
    processed-claims: (var-get total-claims-processed),
    total-settled: (var-get total-amount-settled),
    fund-balance: (var-get fund-balance),
    settlement-fee-rate: (var-get settlement-fee-rate)
  }
)

;; Check if claim qualifies for auto-settlement
(define-read-only (check-auto-settlement-eligibility (claim-id uint))
  (match (map-get? insurance-claims claim-id)
    claim (auto-assess-claim 
      (get claim-amount claim) 
      (get severity-level (get damage-assessment claim)) 
      true)
    false
  )
)

;; Get estimated settlement amount
(define-read-only (estimate-settlement (claim-amount uint) (damage-level uint))
  (calculate-settlement-amount claim-amount damage-level)
)

