;; ScoreFi - Decentralized Game Soundtrack Licensing Platform
;; A trustless marketplace for musicians to license their soundtracks to game developers
;; with automated payment distribution and on-chain rights management

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-already-exists (err u103))
(define-constant err-invalid-price (err u104))
(define-constant err-insufficient-payment (err u105))
(define-constant err-track-inactive (err u106))
(define-constant err-license-expired (err u107))
(define-constant err-invalid-params (err u108))
(define-constant err-contract-paused (err u109))
(define-constant err-transfer-failed (err u110))
(define-constant err-already-licensed (err u111))
(define-constant err-invalid-duration (err u112))

;; Platform fee percentage (2.5% = 250 basis points)
(define-constant platform-fee-bps u250)
(define-constant basis-points u10000)

;; Data Variables
(define-data-var track-id-nonce uint u0)
(define-data-var license-id-nonce uint u0)
(define-data-var contract-paused bool false)
(define-data-var platform-fee-collected uint u0)

;; Data Maps

;; Track registry - stores soundtrack metadata and pricing
(define-map tracks
  uint
  {
    artist: principal,
    metadata-uri: (string-ascii 256),
    price: uint,
    license-type: (string-ascii 20),
    duration-blocks: uint,
    active: bool,
    total-licenses: uint,
    total-revenue: uint,
    created-at: uint,
    exclusive-licensee: (optional principal)
  }
)

;; License registry - stores issued licenses
(define-map licenses
  uint
  {
    track-id: uint,
    licensee: principal,
    license-type: (string-ascii 20),
    purchased-at: uint,
    expires-at: uint,
    active: bool,
    price-paid: uint
  }
)

;; Artist revenue tracking
(define-map artist-revenue
  principal
  {
    total-earned: uint,
    total-tracks: uint,
    total-licenses-sold: uint,
    withdrawable-balance: uint
  }
)

;; Track ownership by artist for easy lookup
(define-map artist-tracks
  { artist: principal, track-id: uint }
  bool
)

;; License ownership tracking
(define-map license-ownership
  { licensee: principal, license-id: uint }
  bool
)

;; Track-specific license tracking (licensee -> track)
(define-map track-licenses
  { track-id: uint, licensee: principal }
  uint
)

;; Rating system for tracks
(define-map track-ratings
  uint
  {
    total-ratings: uint,
    rating-sum: uint,
    average-rating: uint
  }
)

;; User ratings to prevent duplicate ratings
(define-map user-track-ratings
  { user: principal, track-id: uint }
  uint
)

;; Read-only functions

(define-read-only (get-track (track-id uint))
  (map-get? tracks track-id)
)

(define-read-only (get-license (license-id uint))
  (map-get? licenses license-id)
)

(define-read-only (get-artist-revenue (artist principal))
  (default-to
    { total-earned: u0, total-tracks: u0, total-licenses-sold: u0, withdrawable-balance: u0 }
    (map-get? artist-revenue artist)
  )
)

(define-read-only (get-track-rating (track-id uint))
  (map-get? track-ratings track-id)
)

(define-read-only (get-platform-fee-collected)
  (var-get platform-fee-collected)
)

(define-read-only (is-contract-paused)
  (var-get contract-paused)
)

(define-read-only (get-next-track-id)
  (var-get track-id-nonce)
)

(define-read-only (get-next-license-id)
  (var-get license-id-nonce)
)

;; Check if user has valid license for a track
(define-read-only (verify-license (track-id uint) (user principal))
  (let
    (
      (license-id-opt (map-get? track-licenses { track-id: track-id, licensee: user }))
    )
    (match license-id-opt
      license-id
        (match (map-get? licenses license-id)
          license-data
            (and
              (get active license-data)
              (or
                (is-eq (get expires-at license-data) u0)
                (< burn-block-height (get expires-at license-data))
              )
            )
          false
        )
      false
    )
  )
)

;; Check if artist owns track
(define-read-only (is-track-owner (track-id uint) (user principal))
  (match (map-get? tracks track-id)
    track-data (is-eq (get artist track-data) user)
    false
  )
)

;; Calculate platform fee
(define-read-only (calculate-platform-fee (amount uint))
  (/ (* amount platform-fee-bps) basis-points)
)

;; Calculate artist payment
(define-read-only (calculate-artist-payment (amount uint))
  (- amount (calculate-platform-fee amount))
)

;; Public functions

;; Register a new soundtrack
(define-public (register-track (price uint) (metadata-uri (string-ascii 256)) (license-type (string-ascii 20)) (duration-blocks uint))
  (let
    (
      (new-track-id (var-get track-id-nonce))
      (current-revenue (get-artist-revenue tx-sender))
    )
    ;; Validate inputs
    (asserts! (not (var-get contract-paused)) err-contract-paused)
    (asserts! (> price u0) err-invalid-price)
    (asserts! (or (is-eq license-type "standard") (is-eq license-type "exclusive") (is-eq license-type "subscription")) err-invalid-params)
    
    ;; Create track entry
    (map-set tracks new-track-id
      {
        artist: tx-sender,
        metadata-uri: metadata-uri,
        price: price,
        license-type: license-type,
        duration-blocks: duration-blocks,
        active: true,
        total-licenses: u0,
        total-revenue: u0,
        created-at: burn-block-height,
        exclusive-licensee: none
      }
    )
    
    ;; Update artist tracking
    (map-set artist-tracks { artist: tx-sender, track-id: new-track-id } true)
    
    ;; Update artist revenue tracking
    (map-set artist-revenue tx-sender
      {
        total-earned: (get total-earned current-revenue),
        total-tracks: (+ (get total-tracks current-revenue) u1),
        total-licenses-sold: (get total-licenses-sold current-revenue),
        withdrawable-balance: (get withdrawable-balance current-revenue)
      }
    )
    
    ;; Initialize rating data
    (map-set track-ratings new-track-id
      {
        total-ratings: u0,
        rating-sum: u0,
        average-rating: u0
      }
    )
    
    ;; Increment nonce
    (var-set track-id-nonce (+ new-track-id u1))
    (ok new-track-id)
  )
)

;; Purchase a license for a soundtrack
(define-public (purchase-license (track-id uint) (license-type (string-ascii 20)))
  (let
    (
      (track-data (unwrap! (map-get? tracks track-id) err-not-found))
      (new-license-id (var-get license-id-nonce))
      (price (get price track-data))
      (artist (get artist track-data))
      (platform-fee (calculate-platform-fee price))
      (artist-payment (calculate-artist-payment price))
      (artist-rev (get-artist-revenue artist))
      (expires-at (if (> (get duration-blocks track-data) u0)
                     (+ burn-block-height (get duration-blocks track-data))
                     u0))
    )
    ;; Validations
    (asserts! (not (var-get contract-paused)) err-contract-paused)
    (asserts! (get active track-data) err-track-inactive)
    (asserts! (is-eq license-type (get license-type track-data)) err-invalid-params)
    
    ;; Check if exclusive license already exists
    (if (is-eq license-type "exclusive")
      (begin
        (asserts! (is-none (get exclusive-licensee track-data)) err-already-licensed)
        ;; Update track with exclusive licensee
        (map-set tracks track-id
          (merge track-data { exclusive-licensee: (some tx-sender) })
        )
      )
      true
    )
    
    ;; Transfer payment from buyer
    (unwrap! (stx-transfer? price tx-sender (as-contract tx-sender)) err-transfer-failed)
    
    ;; Create license
    (map-set licenses new-license-id
      {
        track-id: track-id,
        licensee: tx-sender,
        license-type: license-type,
        purchased-at: burn-block-height,
        expires-at: expires-at,
        active: true,
        price-paid: price
      }
    )
    
    ;; Update ownership tracking
    (map-set license-ownership { licensee: tx-sender, license-id: new-license-id } true)
    (map-set track-licenses { track-id: track-id, licensee: tx-sender } new-license-id)
    
    ;; Update track statistics
    (map-set tracks track-id
      (merge track-data
        {
          total-licenses: (+ (get total-licenses track-data) u1),
          total-revenue: (+ (get total-revenue track-data) price)
        }
      )
    )
    
    ;; Update artist revenue
    (map-set artist-revenue artist
      {
        total-earned: (+ (get total-earned artist-rev) artist-payment),
        total-tracks: (get total-tracks artist-rev),
        total-licenses-sold: (+ (get total-licenses-sold artist-rev) u1),
        withdrawable-balance: (+ (get withdrawable-balance artist-rev) artist-payment)
      }
    )
    
    ;; Update platform fee collected
    (var-set platform-fee-collected (+ (var-get platform-fee-collected) platform-fee))
    
    ;; Increment license nonce
    (var-set license-id-nonce (+ new-license-id u1))
    (ok new-license-id)
  )
)

;; Artist withdraws earned revenue
(define-public (withdraw-revenue (amount uint))
  (let
    (
      (artist-rev (get-artist-revenue tx-sender))
      (withdrawable (get withdrawable-balance artist-rev))
    )
    (asserts! (not (var-get contract-paused)) err-contract-paused)
    (asserts! (<= amount withdrawable) err-insufficient-payment)
    (asserts! (> amount u0) err-invalid-params)
    
    ;; Transfer STX to artist
    (unwrap! (as-contract (stx-transfer? amount tx-sender tx-sender)) err-transfer-failed)
    
    ;; Update withdrawable balance
    (map-set artist-revenue tx-sender
      (merge artist-rev { withdrawable-balance: (- withdrawable amount) })
    )
    (ok amount)
  )
)

;; Update track price
(define-public (update-track-price (track-id uint) (new-price uint))
  (let
    (
      (track-data (unwrap! (map-get? tracks track-id) err-not-found))
    )
    (asserts! (not (var-get contract-paused)) err-contract-paused)
    (asserts! (is-eq (get artist track-data) tx-sender) err-unauthorized)
    (asserts! (> new-price u0) err-invalid-price)
    
    (map-set tracks track-id (merge track-data { price: new-price }))
    (ok true)
  )
)

;; Deactivate a track
(define-public (deactivate-track (track-id uint))
  (let
    (
      (track-data (unwrap! (map-get? tracks track-id) err-not-found))
    )
    (asserts! (is-eq (get artist track-data) tx-sender) err-unauthorized)
    (map-set tracks track-id (merge track-data { active: false }))
    (ok true)
  )
)

;; Reactivate a track
(define-public (reactivate-track (track-id uint))
  (let
    (
      (track-data (unwrap! (map-get? tracks track-id) err-not-found))
    )
    (asserts! (is-eq (get artist track-data) tx-sender) err-unauthorized)
    (map-set tracks track-id (merge track-data { active: true }))
    (ok true)
  )
)

;; Rate a track (1-5 stars, stored as 1-5 uint)
(define-public (rate-track (track-id uint) (rating uint))
  (let
    (
      (track-data (unwrap! (map-get? tracks track-id) err-not-found))
      (existing-rating (map-get? user-track-ratings { user: tx-sender, track-id: track-id }))
      (rating-data (unwrap! (map-get? track-ratings track-id) err-not-found))
    )
    (asserts! (not (var-get contract-paused)) err-contract-paused)
    (asserts! (and (>= rating u1) (<= rating u5)) err-invalid-params)
    (asserts! (is-none existing-rating) err-already-exists)
    
    ;; Record user rating
    (map-set user-track-ratings { user: tx-sender, track-id: track-id } rating)
    
    ;; Update track rating statistics
    (let
      (
        (new-total (+ (get total-ratings rating-data) u1))
        (new-sum (+ (get rating-sum rating-data) rating))
      )
      (map-set track-ratings track-id
        {
          total-ratings: new-total,
          rating-sum: new-sum,
          average-rating: (/ new-sum new-total)
        }
      )
    )
    (ok true)
  )
)

;; Revoke a license (by artist, for violations)
(define-public (revoke-license (license-id uint))
  (let
    (
      (license-data (unwrap! (map-get? licenses license-id) err-not-found))
      (track-data (unwrap! (map-get? tracks (get track-id license-data)) err-not-found))
    )
    (asserts! (is-eq (get artist track-data) tx-sender) err-unauthorized)
    (map-set licenses license-id (merge license-data { active: false }))
    (ok true)
  )
)

;; Admin functions

;; Pause contract in emergency
(define-public (pause-contract)
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set contract-paused true)
    (ok true)
  )
)

;; Unpause contract
(define-public (unpause-contract)
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set contract-paused false)
    (ok true)
  )
)

;; Withdraw platform fees (owner only)
(define-public (withdraw-platform-fees (amount uint))
  (let
    (
      (collected (var-get platform-fee-collected))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (<= amount collected) err-insufficient-payment)
    (unwrap! (as-contract (stx-transfer? amount tx-sender contract-owner)) err-transfer-failed)
    (var-set platform-fee-collected (- collected amount))
    (ok amount)
  )
)

;; title: scorefi-licensing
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

