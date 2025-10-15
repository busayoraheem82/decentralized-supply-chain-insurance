;; Shipment Monitoring System
;; IoT-enabled tracking system for supply chain insurance with real-time monitoring

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-unauthorized (err u401))
(define-constant err-not-found (err u404))
(define-constant err-invalid-data (err u400))
(define-constant err-shipment-completed (err u405))
(define-constant err-invalid-sensor (err u406))

;; Data Variables
(define-data-var total-shipments uint u0)
(define-data-var total-alerts uint u0)
(define-data-var sensor-update-threshold uint u300) ;; 5 minutes in seconds

;; Data Maps
(define-map shipments (string-ascii 32) {
    shipper: principal,
    carrier: principal,
    destination: (string-ascii 100),
    cargo-type: (string-ascii 50),
    insured-value: uint,
    departure-time: uint,
    expected-arrival: uint,
    status: (string-ascii 20), ;; "in-transit", "delivered", "delayed", "damaged"
    created-block: uint
})

(define-map sensor-data {shipment-id: (string-ascii 32), sensor-type: (string-ascii 20)} {
    latest-reading: int,
    timestamp: uint,
    threshold-min: int,
    threshold-max: int,
    alert-triggered: bool
})

(define-map location-history {shipment-id: (string-ascii 32), checkpoint: uint} {
    latitude: int, ;; multiplied by 1000000 for precision
    longitude: int, ;; multiplied by 1000000 for precision
    timestamp: uint,
    verified: bool
})

(define-map alerts uint {
    shipment-id: (string-ascii 32),
    alert-type: (string-ascii 50), ;; "temperature", "delay", "shock", "deviation"
    severity: (string-ascii 10), ;; "low", "medium", "high", "critical"
    description: (string-ascii 200),
    triggered-at: uint,
    resolved: bool
})

(define-map carriers principal {
    name: (string-ascii 50),
    verified: bool,
    total-shipments: uint,
    successful-deliveries: uint,
    average-delay: uint, ;; in minutes
    registered-block: uint
})

;; Alert ID counter
(define-data-var next-alert-id uint u1)
(define-data-var next-checkpoint-id uint u1)

;; Read-only functions
(define-read-only (get-shipment (shipment-id (string-ascii 32)))
    (map-get? shipments shipment-id)
)

(define-read-only (get-sensor-data (shipment-id (string-ascii 32)) (sensor-type (string-ascii 20)))
    (map-get? sensor-data {shipment-id: shipment-id, sensor-type: sensor-type})
)

(define-read-only (get-location-history (shipment-id (string-ascii 32)) (checkpoint uint))
    (map-get? location-history {shipment-id: shipment-id, checkpoint: checkpoint})
)

(define-read-only (get-alert (alert-id uint))
    (map-get? alerts alert-id)
)

(define-read-only (get-carrier (carrier-address principal))
    (map-get? carriers carrier-address)
)

(define-read-only (get-system-stats)
    {
        total-shipments: (var-get total-shipments),
        total-alerts: (var-get total-alerts),
        sensor-update-threshold: (var-get sensor-update-threshold),
        next-alert-id: (var-get next-alert-id)
    }
)

(define-read-only (calculate-delay (shipment-id (string-ascii 32)))
    (match (map-get? shipments shipment-id)
        shipment-info (let (
            (expected (get expected-arrival shipment-info))
            (current-time stacks-block-height)
        )
        (if (> current-time expected)
            (- current-time expected)
            u0))
        u0
    )
)

;; Public functions
(define-public (register-carrier (name (string-ascii 50)))
    (let ((carrier-data {
        name: name,
        verified: false,
        total-shipments: u0,
        successful-deliveries: u0,
        average-delay: u0,
        registered-block: stacks-block-height
    }))
    (map-set carriers tx-sender carrier-data)
    (ok true))
)

(define-public (verify-carrier (carrier-address principal))
    (let ((carrier-info (unwrap! (map-get? carriers carrier-address) err-not-found)))
    (asserts! (is-eq tx-sender contract-owner) err-unauthorized)
    (map-set carriers carrier-address (merge carrier-info {verified: true}))
    (ok true))
)

(define-public (create-shipment
    (shipment-id (string-ascii 32))
    (carrier principal)
    (destination (string-ascii 100))
    (cargo-type (string-ascii 50))
    (insured-value uint)
    (expected-duration uint))
    (let ((shipment-data {
        shipper: tx-sender,
        carrier: carrier,
        destination: destination,
        cargo-type: cargo-type,
        insured-value: insured-value,
        departure-time: stacks-block-height,
        expected-arrival: (+ stacks-block-height expected-duration),
        status: "in-transit",
        created-block: stacks-block-height
    }))
    (asserts! (is-none (map-get? shipments shipment-id)) err-invalid-data)
    (asserts! (> insured-value u0) err-invalid-data)
    (asserts! (is-some (map-get? carriers carrier)) err-not-found)
    
    (map-set shipments shipment-id shipment-data)
    (var-set total-shipments (+ (var-get total-shipments) u1))
    
    ;; Update carrier statistics
    (match (map-get? carriers carrier)
        carrier-info (map-set carriers carrier
            (merge carrier-info {total-shipments: (+ (get total-shipments carrier-info) u1)}))
        false)
    
    (ok true))
)

(define-public (update-sensor-data
    (shipment-id (string-ascii 32))
    (sensor-type (string-ascii 20))
    (reading int)
    (threshold-min int)
    (threshold-max int))
    (let ((shipment-info (unwrap! (map-get? shipments shipment-id) err-not-found))
          (sensor-key {shipment-id: shipment-id, sensor-type: sensor-type})
          (sensor-info {
            latest-reading: reading,
            timestamp: stacks-block-height,
            threshold-min: threshold-min,
            threshold-max: threshold-max,
            alert-triggered: (or (< reading threshold-min) (> reading threshold-max))
          }))
    (asserts! (is-eq tx-sender (get carrier shipment-info)) err-unauthorized)
    (asserts! (is-eq (get status shipment-info) "in-transit") err-shipment-completed)
    
    (map-set sensor-data sensor-key sensor-info)
    
    ;; Trigger alert if thresholds are exceeded
    (if (or (< reading threshold-min) (> reading threshold-max))
        (begin
            (unwrap! (create-alert shipment-id sensor-type
                (if (< reading threshold-min) "critical" "high")
                (if (< reading threshold-min)
                    "Sensor reading below minimum threshold"
                    "Sensor reading above maximum threshold")) (err u0))
            (ok true))
        (ok true)))
)

(define-public (update-location
    (shipment-id (string-ascii 32))
    (latitude int)
    (longitude int))
    (let ((shipment-info (unwrap! (map-get? shipments shipment-id) err-not-found))
          (checkpoint-id (var-get next-checkpoint-id))
          (location-data {
            latitude: latitude,
            longitude: longitude,
            timestamp: stacks-block-height,
            verified: true
          }))
    (asserts! (is-eq tx-sender (get carrier shipment-info)) err-unauthorized)
    (asserts! (is-eq (get status shipment-info) "in-transit") err-shipment-completed)
    
    (map-set location-history {shipment-id: shipment-id, checkpoint: checkpoint-id} location-data)
    (var-set next-checkpoint-id (+ checkpoint-id u1))
    (ok checkpoint-id))
)

(define-public (create-alert
    (shipment-id (string-ascii 32))
    (alert-type (string-ascii 50))
    (severity (string-ascii 10))
    (description (string-ascii 200)))
    (let ((alert-id (var-get next-alert-id))
          (alert-data {
            shipment-id: shipment-id,
            alert-type: alert-type,
            severity: severity,
            description: description,
            triggered-at: stacks-block-height,
            resolved: false
          }))
    (asserts! (is-some (map-get? shipments shipment-id)) err-not-found)
    
    (map-set alerts alert-id alert-data)
    (var-set next-alert-id (+ alert-id u1))
    (var-set total-alerts (+ (var-get total-alerts) u1))
    (ok alert-id))
)

(define-public (resolve-alert (alert-id uint))
    (let ((alert-info (unwrap! (map-get? alerts alert-id) err-not-found)))
    (asserts! (is-eq tx-sender contract-owner) err-unauthorized)
    (map-set alerts alert-id (merge alert-info {resolved: true}))
    (ok true))
)

(define-public (complete-shipment
    (shipment-id (string-ascii 32))
    (final-status (string-ascii 20)))
    (let ((shipment-info (unwrap! (map-get? shipments shipment-id) err-not-found))
          (carrier-address (get carrier shipment-info)))
    (asserts! (is-eq tx-sender carrier-address) err-unauthorized)
    (asserts! (is-eq (get status shipment-info) "in-transit") err-shipment-completed)
    
    ;; Update shipment status
    (map-set shipments shipment-id (merge shipment-info {status: final-status}))
    
    ;; Update carrier statistics
    (match (map-get? carriers carrier-address)
        carrier-info (let (
            (successful (if (is-eq final-status "delivered") u1 u0))
            (delay-time (calculate-delay shipment-id))
        )
        (map-set carriers carrier-address
            (merge carrier-info {
                successful-deliveries: (+ (get successful-deliveries carrier-info) successful),
                average-delay: (/ (+ (* (get average-delay carrier-info) (get total-shipments carrier-info)) delay-time)
                                 (+ (get total-shipments carrier-info) u1))
            })))
        false)
    
    (ok true))
)

(define-public (emergency-alert
    (shipment-id (string-ascii 32))
    (description (string-ascii 200)))
    (let ((shipment-info (unwrap! (map-get? shipments shipment-id) err-not-found)))
    (asserts! (is-eq tx-sender (get carrier shipment-info)) err-unauthorized)
    (unwrap! (create-alert shipment-id "emergency" "critical" description) (err u0))
    (ok true))
)

;; title: shipment-monitoring-system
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

