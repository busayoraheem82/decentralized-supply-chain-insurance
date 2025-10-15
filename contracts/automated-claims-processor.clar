;; Automated Claims Processor
;; Processes insurance claims automatically based on IoT sensor data and predefined policies

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-unauthorized (err u401))
(define-constant err-not-found (err u404))
(define-constant err-invalid-amount (err u400))
(define-constant err-claim-exists (err u409))
(define-constant err-policy-expired (err u410))
(define-constant err-insufficient-funds (err u402))
(define-constant err-claim-processed (err u411))

;; Data Variables
(define-data-var total-policies uint u0)
(define-data-var total-claims uint u0)
(define-data-var total-payouts uint u0)
(define-data-var platform-fee-percentage uint u2) ;; 2% processing fee

;; Data Maps
(define-map insurance-policies (string-ascii 32) {
    policyholder: principal,
    shipment-id: (string-ascii 32),
    premium-paid: uint,
    coverage-amount: uint,
    policy-type: (string-ascii 30), ;; "comprehensive", "damage-only", "delay-only"
    start-time: uint,
    expiry-time: uint,
    active: bool,
    created-block: uint
})

(define-map claims uint {
    policy-id: (string-ascii 32),
    claimant: principal,
    claim-type: (string-ascii 30), ;; "damage", "delay", "loss", "temperature"
    evidence-hash: (string-ascii 64), ;; IPFS hash of evidence
    claim-amount: uint,
    status: (string-ascii 20), ;; "pending", "approved", "rejected", "paid"
    filed-at: uint,
    processed-at: uint,
    auto-approved: bool
})

(define-map claim-evidence {claim-id: uint, evidence-type: (string-ascii 20)} {
    data-hash: (string-ascii 64),
    verified: bool,
    timestamp: uint,
    source: (string-ascii 30) ;; "sensor", "carrier", "third-party"
})

(define-map policy-conditions {policy-id: (string-ascii 32), condition-type: (string-ascii 30)} {
    threshold-value: int,
    operator: (string-ascii 10), ;; "gt", "lt", "eq", "gte", "lte"
    coverage-percentage: uint, ;; percentage of policy amount
    auto-trigger: bool
})

(define-map payouts uint {
    claim-id: uint,
    recipient: principal,
    amount: uint,
    processing-fee: uint,
    paid-at: uint,
    transaction-hash: (string-ascii 64)
})

;; Claim ID counter
(define-data-var next-claim-id uint u1)
(define-data-var next-payout-id uint u1)

;; Read-only functions
(define-read-only (get-policy (policy-id (string-ascii 32)))
    (map-get? insurance-policies policy-id)
)

(define-read-only (get-claim (claim-id uint))
    (map-get? claims claim-id)
)

(define-read-only (get-claim-evidence (claim-id uint) (evidence-type (string-ascii 20)))
    (map-get? claim-evidence {claim-id: claim-id, evidence-type: evidence-type})
)

(define-read-only (get-policy-condition (policy-id (string-ascii 32)) (condition-type (string-ascii 30)))
    (map-get? policy-conditions {policy-id: policy-id, condition-type: condition-type})
)

(define-read-only (get-payout (payout-id uint))
    (map-get? payouts payout-id)
)

(define-read-only (get-platform-stats)
    {
        total-policies: (var-get total-policies),
        total-claims: (var-get total-claims),
        total-payouts: (var-get total-payouts),
        platform-fee-percentage: (var-get platform-fee-percentage),
        next-claim-id: (var-get next-claim-id)
    }
)

(define-read-only (calculate-payout (policy-id (string-ascii 32)) (claim-type (string-ascii 30)) (damage-percentage uint))
    (match (map-get? insurance-policies policy-id)
        policy-info (let (
            (coverage (get coverage-amount policy-info))
            (base-payout (/ (* coverage damage-percentage) u100))
            (fee (/ (* base-payout (var-get platform-fee-percentage)) u100))
            (net-payout (- base-payout fee))
        )
        {
            base-payout: base-payout,
            processing-fee: fee,
            net-payout: net-payout,
            coverage-amount: coverage
        })
        {
            base-payout: u0,
            processing-fee: u0,
            net-payout: u0,
            coverage-amount: u0
        }
    )
)

;; Public functions
(define-public (create-policy
    (policy-id (string-ascii 32))
    (shipment-id (string-ascii 32))
    (coverage-amount uint)
    (policy-type (string-ascii 30))
    (duration-blocks uint))
    (let ((premium (/ coverage-amount u20)) ;; 5% premium rate
          (policy-data {
            policyholder: tx-sender,
            shipment-id: shipment-id,
            premium-paid: premium,
            coverage-amount: coverage-amount,
            policy-type: policy-type,
            start-time: stacks-block-height,
            expiry-time: (+ stacks-block-height duration-blocks),
            active: true,
            created-block: stacks-block-height
          }))
    (asserts! (is-none (map-get? insurance-policies policy-id)) err-claim-exists)
    (asserts! (> coverage-amount u0) err-invalid-amount)
    (asserts! (> duration-blocks u0) err-invalid-amount)
    
    (map-set insurance-policies policy-id policy-data)
    (var-set total-policies (+ (var-get total-policies) u1))
    
    ;; Simulate premium payment (print for testnet)
    (print {action: "premium-payment", policy-id: policy-id, amount: premium, policyholder: tx-sender})
    (ok policy-id))
)

(define-public (add-policy-condition
    (policy-id (string-ascii 32))
    (condition-type (string-ascii 30))
    (threshold-value int)
    (operator (string-ascii 10))
    (coverage-percentage uint)
    (auto-trigger bool))
    (let ((policy-info (unwrap! (map-get? insurance-policies policy-id) err-not-found))
          (condition-data {
            threshold-value: threshold-value,
            operator: operator,
            coverage-percentage: coverage-percentage,
            auto-trigger: auto-trigger
          }))
    (asserts! (is-eq tx-sender (get policyholder policy-info)) err-unauthorized)
    (asserts! (<= coverage-percentage u100) err-invalid-amount)
    
    (map-set policy-conditions {policy-id: policy-id, condition-type: condition-type} condition-data)
    (ok true))
)

(define-public (file-claim
    (policy-id (string-ascii 32))
    (claim-type (string-ascii 30))
    (evidence-hash (string-ascii 64))
    (claim-amount uint))
    (let ((policy-info (unwrap! (map-get? insurance-policies policy-id) err-not-found))
          (claim-id (var-get next-claim-id))
          (claim-data {
            policy-id: policy-id,
            claimant: tx-sender,
            claim-type: claim-type,
            evidence-hash: evidence-hash,
            claim-amount: claim-amount,
            status: "pending",
            filed-at: stacks-block-height,
            processed-at: u0,
            auto-approved: false
          }))
    (asserts! (is-eq tx-sender (get policyholder policy-info)) err-unauthorized)
    (asserts! (get active policy-info) err-policy-expired)
    (asserts! (< stacks-block-height (get expiry-time policy-info)) err-policy-expired)
    (asserts! (<= claim-amount (get coverage-amount policy-info)) err-invalid-amount)
    
    (map-set claims claim-id claim-data)
    (var-set next-claim-id (+ claim-id u1))
    (var-set total-claims (+ (var-get total-claims) u1))
    
    ;; Check for auto-approval conditions
    (match (map-get? policy-conditions {policy-id: policy-id, condition-type: claim-type})
        condition-info (if (get auto-trigger condition-info)
                          (begin
                              (unwrap! (auto-process-claim claim-id) (err u0))
                              (ok claim-id))
                          (ok claim-id))
        (ok claim-id)))
)

(define-public (add-claim-evidence
    (claim-id uint)
    (evidence-type (string-ascii 20))
    (data-hash (string-ascii 64))
    (source (string-ascii 30)))
    (let ((claim-info (unwrap! (map-get? claims claim-id) err-not-found))
          (evidence-data {
            data-hash: data-hash,
            verified: (is-eq source "sensor"), ;; Auto-verify sensor data
            timestamp: stacks-block-height,
            source: source
          }))
    (asserts! (is-eq tx-sender (get claimant claim-info)) err-unauthorized)
    (asserts! (is-eq (get status claim-info) "pending") err-claim-processed)
    
    (map-set claim-evidence {claim-id: claim-id, evidence-type: evidence-type} evidence-data)
    (ok true))
)

(define-public (auto-process-claim (claim-id uint))
    (let ((claim-info (unwrap! (map-get? claims claim-id) err-not-found))
          (policy-info (unwrap! (map-get? insurance-policies (get policy-id claim-info)) err-not-found))
          (condition-info (map-get? policy-conditions {policy-id: (get policy-id claim-info), condition-type: (get claim-type claim-info)})))
    (asserts! (is-eq (get status claim-info) "pending") err-claim-processed)
    
    (match condition-info
        condition (if (get auto-trigger condition)
                     (let (
                         (damage-percentage (get coverage-percentage condition))
                         (payout-calc (calculate-payout (get policy-id claim-info) (get claim-type claim-info) damage-percentage))
                     )
                     ;; Auto-approve claim
                     (map-set claims claim-id
                         (merge claim-info {
                             status: "approved",
                             processed-at: stacks-block-height,
                             auto-approved: true
                         }))
                     
                     ;; Process payout
                     (unwrap! (process-payout claim-id (get net-payout payout-calc)) (err u0))
                     (ok true))
                     (ok false))
        (ok false)))
)

(define-public (manual-review-claim
    (claim-id uint)
    (approved bool)
    (payout-amount uint))
    (let ((claim-info (unwrap! (map-get? claims claim-id) err-not-found)))
    (asserts! (is-eq tx-sender contract-owner) err-unauthorized)
    (asserts! (is-eq (get status claim-info) "pending") err-claim-processed)
    
    (map-set claims claim-id
        (merge claim-info {
            status: (if approved "approved" "rejected"),
            processed-at: stacks-block-height,
            auto-approved: false
        }))
    
    (if approved
        (begin
            (unwrap! (process-payout claim-id payout-amount) (err u0))
            true)
        true)
    
    (ok true))
)

(define-public (process-payout (claim-id uint) (amount uint))
    (let ((claim-info (unwrap! (map-get? claims claim-id) err-not-found))
          (payout-id (var-get next-payout-id))
          (processing-fee (/ (* amount (var-get platform-fee-percentage)) u100))
          (payout-data {
            claim-id: claim-id,
            recipient: (get claimant claim-info),
            amount: amount,
            processing-fee: processing-fee,
            paid-at: stacks-block-height,
            transaction-hash: "pending"
          }))
    (asserts! (is-eq (get status claim-info) "approved") err-unauthorized)
    (asserts! (> amount u0) err-invalid-amount)
    
    ;; Update claim status to paid
    (map-set claims claim-id (merge claim-info {status: "paid"}))
    
    ;; Record payout
    (map-set payouts payout-id payout-data)
    (var-set next-payout-id (+ payout-id u1))
    (var-set total-payouts (+ (var-get total-payouts) amount))
    
    ;; Simulate STX transfer (print for testnet)
    (print {action: "insurance-payout", claim-id: claim-id, recipient: (get claimant claim-info), amount: amount})
    (ok payout-id))
)

(define-public (dispute-claim (claim-id uint) (reason (string-ascii 200)))
    (let ((claim-info (unwrap! (map-get? claims claim-id) err-not-found)))
    (asserts! (or (is-eq tx-sender (get claimant claim-info)) (is-eq tx-sender contract-owner)) err-unauthorized)
    
    (map-set claims claim-id (merge claim-info {status: "disputed"}))
    (print {action: "claim-dispute", claim-id: claim-id, reason: reason, disputant: tx-sender})
    (ok true))
)

(define-public (update-platform-fee (new-fee uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-unauthorized)
        (asserts! (<= new-fee u10) err-invalid-amount) ;; Max 10% fee
        (var-set platform-fee-percentage new-fee)
        (ok true))
)

(define-public (deactivate-policy (policy-id (string-ascii 32)))
    (let ((policy-info (unwrap! (map-get? insurance-policies policy-id) err-not-found)))
    (asserts! (is-eq tx-sender (get policyholder policy-info)) err-unauthorized)
    (map-set insurance-policies policy-id (merge policy-info {active: false}))
    (ok true))
)

;; title: automated-claims-processor
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;

