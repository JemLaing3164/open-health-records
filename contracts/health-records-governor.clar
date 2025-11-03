;; health-records-governor
;; Governance logic and proposal lifecycle for health-records

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-already-voted (err u103))
(define-constant err-proposal-expired (err u104))
(define-constant err-proposal-active (err u105))
(define-constant err-insufficient-tokens (err u106))
(define-constant err-invalid-params (err u107))
(define-constant err-already-executed (err u108))
(define-constant err-quorum-not-met (err u109))

;; Proposal status constants
(define-constant status-pending u1)
(define-constant status-active u2)
(define-constant status-passed u3)
(define-constant status-rejected u4)
(define-constant status-executed u5)

;; Data Variables
(define-data-var proposal-counter uint u0)
(define-data-var min-proposal-threshold uint u10000) ;; Minimum tokens to create proposal
(define-data-var voting-period uint u1440) ;; ~10 days in blocks
(define-data-var quorum-percentage uint u2000) ;; 20% = 2000 basis points
(define-data-var execution-delay uint u144) ;; ~1 day delay
(define-data-var total-governance-tokens uint u1000000)

;; Data Maps
(define-map proposals
  uint
  {
    proposer: principal,
    title: (string-utf8 100),
    description: (string-utf8 500),
    start-block: uint,
    end-block: uint,
    votes-for: uint,
    votes-against: uint,
    status: uint,
    executed: bool,
    execution-block: uint
  }
)

(define-map votes
  { proposal-id: uint, voter: principal }
  { amount: uint, support: bool, voted-at: uint }
)

(define-map governance-tokens
  principal
  { balance: uint, delegated-to: (optional principal) }
)

(define-map vote-delegation
  principal
  { delegate: principal, delegated-amount: uint }
)

(define-map proposal-execution-data
  uint
  { executed-by: principal, execution-timestamp: uint }
)

;; Private Functions
(define-private (has-voted (proposal-id uint) (voter principal))
  (is-some (map-get? votes { proposal-id: proposal-id, voter: voter }))
)

(define-private (get-voting-power (user principal))
  (match (map-get? governance-tokens user)
    token-data (get balance token-data)
    u0
  )
)

(define-private (calculate-quorum-required)
  (/ (* (var-get total-governance-tokens) (var-get quorum-percentage)) u10000)
)

(define-private (is-proposal-passed (proposal-id uint))
  (match (map-get? proposals proposal-id)
    proposal-data
      (let
        (
          (total-votes (+ (get votes-for proposal-data) (get votes-against proposal-data)))
          (quorum (calculate-quorum-required))
        )
        (and
          (>= total-votes quorum)
          (> (get votes-for proposal-data) (get votes-against proposal-data))
        )
      )
    false
  )
)

;; Read Only Functions
(define-read-only (get-proposal (proposal-id uint))
  (map-get? proposals proposal-id)
)

(define-read-only (get-vote (proposal-id uint) (voter principal))
  (map-get? votes { proposal-id: proposal-id, voter: voter })
)

(define-read-only (get-token-balance (user principal))
  (get-voting-power user)
)

(define-read-only (get-proposal-count)
  (var-get proposal-counter)
)

(define-read-only (get-voting-period)
  (var-get voting-period)
)

(define-read-only (get-quorum-percentage)
  (var-get quorum-percentage)
)

(define-read-only (get-min-proposal-threshold)
  (var-get min-proposal-threshold)
)

(define-read-only (can-execute (proposal-id uint))
  (match (get-proposal proposal-id)
    proposal-data
      (and
        (is-eq (get status proposal-data) status-passed)
        (not (get executed proposal-data))
        (>= stacks-block-height 
          (+ (get end-block proposal-data) (var-get execution-delay))
        )
      )
    false
  )
)

(define-read-only (get-proposal-status (proposal-id uint))
  (match (get-proposal proposal-id)
    proposal-data (ok (get status proposal-data))
    err-not-found
  )
)

;; Public Functions
(define-public (mint-governance-tokens (recipient principal) (amount uint))
  (let
    (
      (current-balance (get-voting-power recipient))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    
    (map-set governance-tokens recipient {
      balance: (+ current-balance amount),
      delegated-to: none
    })
    
    (var-set total-governance-tokens 
      (+ (var-get total-governance-tokens) amount)
    )
    
    (ok true)
  )
)

(define-public (create-proposal
  (title (string-utf8 100))
  (description (string-utf8 500))
)
  (let
    (
      (proposal-id (+ (var-get proposal-counter) u1))
      (proposer-balance (get-voting-power tx-sender))
    )
    (asserts! (>= proposer-balance (var-get min-proposal-threshold)) err-insufficient-tokens)
    
    (map-set proposals proposal-id {
      proposer: tx-sender,
      title: title,
      description: description,
      start-block: stacks-block-height,
      end-block: (+ stacks-block-height (var-get voting-period)),
      votes-for: u0,
      votes-against: u0,
      status: status-active,
      executed: false,
      execution-block: u0
    })
    
    (var-set proposal-counter proposal-id)
    
    (ok proposal-id)
  )
)

(define-public (vote (proposal-id uint) (support bool))
  (let
    (
      (proposal-data (unwrap! (get-proposal proposal-id) err-not-found))
      (voter-power (get-voting-power tx-sender))
    )
    (asserts! (not (has-voted proposal-id tx-sender)) err-already-voted)
    (asserts! (> voter-power u0) err-insufficient-tokens)
    (asserts! (is-eq (get status proposal-data) status-active) err-proposal-expired)
    (asserts! (<= stacks-block-height (get end-block proposal-data)) err-proposal-expired)
    
    (map-set votes
      { proposal-id: proposal-id, voter: tx-sender }
      {
        amount: voter-power,
        support: support,
        voted-at: stacks-block-height
      }
    )
    
    (map-set proposals proposal-id
      (merge proposal-data {
        votes-for: (if support
          (+ (get votes-for proposal-data) voter-power)
          (get votes-for proposal-data)
        ),
        votes-against: (if (not support)
          (+ (get votes-against proposal-data) voter-power)
          (get votes-against proposal-data)
        )
      })
    )
    
    (ok true)
  )
)

(define-public (finalize-proposal (proposal-id uint))
  (let
    (
      (proposal-data (unwrap! (get-proposal proposal-id) err-not-found))
    )
    (asserts! (is-eq (get status proposal-data) status-active) err-invalid-params)
    (asserts! (> stacks-block-height (get end-block proposal-data)) err-proposal-active)
    
    (let
      (
        (passed (is-proposal-passed proposal-id))
      )
      (map-set proposals proposal-id
        (merge proposal-data {
          status: (if passed status-passed status-rejected)
        })
      )
      
      (ok passed)
    )
  )
)

(define-public (execute-proposal (proposal-id uint))
  (let
    (
      (proposal-data (unwrap! (get-proposal proposal-id) err-not-found))
    )
    (asserts! (can-execute proposal-id) err-unauthorized)
    
    (map-set proposals proposal-id
      (merge proposal-data {
        executed: true,
        status: status-executed,
        execution-block: stacks-block-height
      })
    )
    
    (map-set proposal-execution-data proposal-id {
      executed-by: tx-sender,
      execution-timestamp: stacks-block-height
    })
    
    (ok true)
  )
)

(define-public (delegate-votes (delegate principal))
  (let
    (
      (delegator-balance (get-voting-power tx-sender))
    )
    (asserts! (> delegator-balance u0) err-insufficient-tokens)
    (asserts! (not (is-eq tx-sender delegate)) err-invalid-params)
    
    (map-set governance-tokens tx-sender {
      balance: delegator-balance,
      delegated-to: (some delegate)
    })
    
    (ok true)
  )
)

(define-public (update-voting-period (new-period uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (> new-period u0) err-invalid-params)
    (var-set voting-period new-period)
    (ok true)
  )
)

(define-public (update-quorum (new-quorum uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (and (> new-quorum u0) (<= new-quorum u10000)) err-invalid-params)
    (var-set quorum-percentage new-quorum)
    (ok true)
  )
)

(define-public (update-proposal-threshold (new-threshold uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set min-proposal-threshold new-threshold)
    (ok true)
  )
)

;; title: health-records-governor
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

