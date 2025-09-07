;; Cross-Chain Atomic Swap Optimization Contract
;; Compatible with older Clarinet versions

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-UNAUTHORIZED (err u100))
(define-constant ERR-INVALID-SWAP (err u101))
(define-constant ERR-SWAP-NOT-FOUND (err u102))
(define-constant ERR-SWAP-ALREADY-EXISTS (err u103))
(define-constant ERR-SWAP-EXPIRED (err u104))
(define-constant ERR-SWAP-COMPLETED (err u105))
(define-constant ERR-INVALID-SECRET (err u106))
(define-constant ERR-INSUFFICIENT-AMOUNT (err u107))
(define-constant ERR-INVALID-TIMELOCK (err u108))
(define-constant ERR-INVALID-CHAIN (err u109))
(define-constant ERR-FEE-TOO-HIGH (err u110))

;; Data Variables
(define-data-var next-swap-id uint u1)
(define-data-var total-volume uint u0)
(define-data-var swap-fee uint u1000) ;; 0.1% fee (1000 = 0.001 * 1000000)
(define-data-var contract-paused bool false)

;; Data Maps
(define-map swaps 
  uint 
  {
    initiator: principal,
    participant: principal,
    amount: uint,
    secret-hash: (buff 32),
    timelock: uint,
    target-chain: (string-ascii 20),
    target-address: (string-ascii 64),
    status: uint, ;; 1=active, 2=completed, 3=refunded, 4=paused
    created-at: uint,
    fee-paid: uint
  }
)

(define-map user-swap-count principal uint)
(define-map swap-secrets uint (buff 32))
(define-map chain-configs 
  (string-ascii 20)
  {
    min-confirmations: uint,
    base-fee: uint,
    enabled: bool
  }
)

;; Fee tier mapping: 0=normal, 1=reduced(10+ swaps), 2=premium(50+ swaps)
(define-map user-fee-tier principal uint)

;; Read-only functions

(define-read-only (get-swap (swap-id uint))
  (map-get? swaps swap-id)
)

(define-read-only (get-user-swap-count (user principal))
  (default-to u0 (map-get? user-swap-count user))
)

(define-read-only (get-swap-fee)
  (var-get swap-fee)
)

(define-read-only (get-total-volume)
  (var-get total-volume)
)

(define-read-only (get-next-swap-id)
  (var-get next-swap-id)
)

(define-read-only (get-user-fee-tier (user principal))
  (let ((swap-count (get-user-swap-count user)))
    (if (>= swap-count u50)
        u2 ;; premium tier - 50% discount
        (if (>= swap-count u10)
            u1 ;; reduced tier - 25% discount
            u0 ;; normal tier - no discount
        )
    )
  )
)

(define-read-only (calculate-fee (amount uint) (user principal))
  (let (
    (base-fee (var-get swap-fee))
    (tier (get-user-fee-tier user))
    (discount-multiplier (if (is-eq tier u2) u500000 ;; 50% discount
                         (if (is-eq tier u1) u750000 ;; 25% discount
                         u1000000))) ;; no discount
  )
    (/ (* amount base-fee discount-multiplier) u1000000000000)
  )
)

(define-read-only (is-swap-expired (swap-id uint))
  (match (map-get? swaps swap-id)
    swap (> stacks-block-height (get timelock swap))
    false
  )
)

(define-read-only (get-chain-config (chain (string-ascii 20)))
  (map-get? chain-configs chain)
)

(define-read-only (is-contract-paused)
  (var-get contract-paused)
)

(define-read-only (get-swap-status (swap-id uint))
  (match (map-get? swaps swap-id)
    swap (get status swap)
    u0
  )
)

;; Private functions

(define-private (increment-user-swap-count (user principal))
  (let ((current-count (get-user-swap-count user)))
    (map-set user-swap-count user (+ current-count u1))
  )
)

(define-private (is-valid-chain (chain (string-ascii 20)))
  (match (get-chain-config chain)
    config (get enabled config)
    false
  )
)

;; Public functions

(define-public (initialize-swap 
  (participant principal)
  (amount uint)
  (secret-hash (buff 32))
  (timelock-blocks uint)
  (target-chain (string-ascii 20))
  (target-address (string-ascii 64))
)
  (let (
    (swap-id (var-get next-swap-id))
    (fee (calculate-fee amount tx-sender))
    (net-amount (- amount fee))
    (timelock (+ stacks-block-height timelock-blocks))
  )
  
  ;; Basic validations
  (asserts! (not (var-get contract-paused)) (err u111))
  (asserts! (> amount u1000) ERR-INSUFFICIENT-AMOUNT) ;; minimum amount
  (asserts! (> timelock-blocks u10) ERR-INVALID-TIMELOCK) ;; minimum 10 blocks
  (asserts! (< timelock-blocks u1440) ERR-INVALID-TIMELOCK) ;; maximum 1440 blocks
  (asserts! (is-valid-chain target-chain) ERR-INVALID-CHAIN)
  (asserts! (not (is-eq tx-sender participant)) (err u112)) ;; cannot swap with self
  ;; Transfer STX to contract
  (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
  
  ;; Create swap record
  (map-set swaps swap-id {
    initiator: tx-sender,
    participant: participant,
    amount: net-amount,
    secret-hash: secret-hash,
    timelock: timelock,
    target-chain: target-chain,
    target-address: target-address,
    status: u1, ;; active
    created-at: stacks-block-height,
    fee-paid: fee
  })
  
  ;; Update counters and tracking
  (increment-user-swap-count tx-sender)
  (increment-user-swap-count participant)
  (var-set next-swap-id (+ swap-id u1))
  (var-set total-volume (+ (var-get total-volume) amount))
  
  (ok swap-id)
  )
)

(define-public (complete-swap (swap-id uint) (secret (buff 32)))
  (let (
    (swap-data (unwrap! (map-get? swaps swap-id) ERR-SWAP-NOT-FOUND))
  )
  
  ;; Validations
  (asserts! (is-eq (sha256 secret) (get secret-hash swap-data)) ERR-INVALID-SECRET)
  (asserts! (is-eq (get status swap-data) u1) ERR-SWAP-COMPLETED) ;; must be active
  (asserts! (<= stacks-block-height (get timelock swap-data)) ERR-SWAP-EXPIRED)
  (asserts! (is-eq tx-sender (get participant swap-data)) ERR-UNAUTHORIZED)
  
  ;; Store secret and update status
  (map-set swap-secrets swap-id secret)
  (map-set swaps swap-id (merge swap-data { status: u2 })) ;; completed
  
  ;; Transfer funds to participant
  (try! (as-contract (stx-transfer? (get amount swap-data) tx-sender (get participant swap-data))))
  
  (ok true)
  )
)

(define-public (refund-swap (swap-id uint))
  (let (
    (swap-data (unwrap! (map-get? swaps swap-id) ERR-SWAP-NOT-FOUND))
  )
  
  ;; Validations
  (asserts! (is-eq tx-sender (get initiator swap-data)) ERR-UNAUTHORIZED)
  (asserts! (is-eq (get status swap-data) u1) ERR-SWAP-COMPLETED) ;; must be active
  (asserts! (> stacks-block-height (get timelock swap-data)) ERR-SWAP-EXPIRED)
  
  ;; Update status
  (map-set swaps swap-id (merge swap-data { status: u3 })) ;; refunded
  
  ;; Refund amount + fee to initiator
  (try! (as-contract (stx-transfer? (+ (get amount swap-data) (get fee-paid swap-data)) 
                                   tx-sender 
                                   (get initiator swap-data))))
  
  (ok true)
  )
)

(define-public (get-swap-secret (swap-id uint))
  (let (
    (swap-data (unwrap! (map-get? swaps swap-id) ERR-SWAP-NOT-FOUND))
  )
    ;; Only allow retrieval if swap is completed and caller is initiator
    (asserts! (is-eq (get status swap-data) u2) (err u113))
    (asserts! (is-eq tx-sender (get initiator swap-data)) ERR-UNAUTHORIZED)
    (ok (map-get? swap-secrets swap-id))
  )
)
;; Admin functions

(define-public (set-swap-fee (new-fee uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (asserts! (<= new-fee u5000) ERR-FEE-TOO-HIGH) ;; max 0.5% fee
    (var-set swap-fee new-fee)
    (ok true)
  )
)

(define-public (configure-chain 
  (chain (string-ascii 20))
  (min-confirmations uint)
  (base-fee uint)
  (enabled bool)
)
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (map-set chain-configs chain {
      min-confirmations: min-confirmations,
      base-fee: base-fee,
      enabled: enabled
    })
    (ok true)
  )
)

(define-public (pause-contract)
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (var-set contract-paused true)
    (ok true)
  )
)

(define-public (unpause-contract)
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (var-set contract-paused false)
    (ok true)
  )
)

(define-public (emergency-refund (swap-id uint))
  (let (
    (swap-data (unwrap! (map-get? swaps swap-id) ERR-SWAP-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (asserts! (is-eq (get status swap-data) u1) ERR-SWAP-COMPLETED) ;; must be active
    
    ;; Update status to refunded
    (map-set swaps swap-id (merge swap-data { status: u3 }))
    
    ;; Emergency refund to initiator
    (try! (as-contract (stx-transfer? (+ (get amount swap-data) (get fee-paid swap-data))
                                     tx-sender 
                                     (get initiator swap-data))))
    (ok true)
  )
)

(define-public (withdraw-fees (amount uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (asserts! (<= amount (stx-get-balance (as-contract tx-sender))) (err u114))
    (try! (as-contract (stx-transfer? amount tx-sender CONTRACT-OWNER)))
    (ok true)
  )
)
;; Batch operation for multiple swaps (gas optimization)
(define-public (batch-initialize-swaps 
  (swaps-data (list 5 {
    participant: principal,
    amount: uint,
    secret-hash: (buff 32),
    timelock-blocks: uint,
    target-chain: (string-ascii 20),
    target-address: (string-ascii 64)
  }))
)
  (begin
    (asserts! (not (var-get contract-paused)) (err u111))
    (fold batch-initialize-helper swaps-data (ok (list)))
  )
)

(define-private (batch-initialize-helper
  (swap-data {
    participant: principal,
    amount: uint,
    secret-hash: (buff 32),
    timelock-blocks: uint,
    target-chain: (string-ascii 20),
    target-address: (string-ascii 64)
  })
  (acc (response (list 5 uint) uint))
)
  (match acc
    success-list
      (match (initialize-swap
                (get participant swap-data)
                (get amount swap-data)
                (get secret-hash swap-data)
                (get timelock-blocks swap-data)
                (get target-chain swap-data)
                (get target-address swap-data))
        swap-id 
          (ok (unwrap! (as-max-len? (append success-list swap-id) u5) (err u999)))
        error-code 
          (err error-code)
      )
    error (err error)
  )
)
;; Initialize default chain configurations
(map-set chain-configs "bitcoin" { min-confirmations: u6, base-fee: u1000, enabled: true })
(map-set chain-configs "ethereum" { min-confirmations: u12, base-fee: u2000, enabled: true })
(map-set chain-configs "polygon" { min-confirmations: u20, base-fee: u500, enabled: true })
(map-set chain-configs "bsc" { min-confirmations: u15, base-fee: u750, enabled: true })