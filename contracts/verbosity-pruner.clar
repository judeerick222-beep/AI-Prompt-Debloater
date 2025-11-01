;; verbosity-pruner.clar
;; Removes hedging language and filler words while preserving intent and constraints

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-invalid-prompt (err u101))
(define-constant err-insufficient-payment (err u102))
(define-constant err-prompt-not-found (err u103))
(define-constant err-unauthorized (err u104))

;; Fee configuration (in microSTX)
(define-constant processing-fee u1000000) ;; 1 STX

;; Data variables
(define-data-var total-prompts-processed uint u0)
(define-data-var total-fees-collected uint u0)
(define-data-var service-enabled bool true)

;; Data maps
(define-map prompts
    { prompt-id: uint }
    {
        submitter: principal,
        original-text: (string-ascii 2000),
        optimized-text: (string-ascii 500),
        original-length: uint,
        optimized-length: uint,
        compression-ratio: uint,
        quality-score: uint,
        timestamp: uint,
        status: (string-ascii 20)
    }
)

(define-map user-submissions
    { user: principal }
    {
        total-submitted: uint,
        total-optimized: uint,
        average-compression: uint,
        last-submission: uint
    }
)

(define-map prompt-stats
    { prompt-id: uint }
    {
        words-removed: uint,
        hedging-count: uint,
        filler-count: uint,
        redundancy-count: uint
    }
)

;; Read-only functions
(define-read-only (get-prompt (prompt-id uint))
    (ok (map-get? prompts { prompt-id: prompt-id }))
)

(define-read-only (get-user-stats (user principal))
    (ok (map-get? user-submissions { user: user }))
)

(define-read-only (get-prompt-stats (prompt-id uint))
    (ok (map-get? prompt-stats { prompt-id: prompt-id }))
)

(define-read-only (get-total-processed)
    (ok (var-get total-prompts-processed))
)

(define-read-only (get-fees-collected)
    (ok (var-get total-fees-collected))
)

(define-read-only (is-service-enabled)
    (ok (var-get service-enabled))
)

(define-read-only (get-processing-fee)
    (ok processing-fee)
)

(define-read-only (calculate-compression-ratio (original-len uint) (optimized-len uint))
    (ok (if (> original-len u0)
        (/ (* (- original-len optimized-len) u100) original-len)
        u0
    ))
)

;; Private functions
(define-private (validate-prompt-length (text (string-ascii 2000)))
    (let ((length (len text)))
        (and (>= length u10) (<= length u2000))
    )
)

(define-private (calculate-quality-score (compression uint) (words-removed uint))
    (let (
        (compression-score (if (>= compression u50) u50 compression))
        (removal-score (if (>= words-removed u20) u50 (/ (* words-removed u50) u20)))
    )
        (+ compression-score removal-score)
    )
)

(define-private (update-user-stats (user principal) (compression uint))
    (let (
        (current-stats (default-to 
            { total-submitted: u0, total-optimized: u0, average-compression: u0, last-submission: u0 }
            (map-get? user-submissions { user: user })
        ))
        (new-total (+ (get total-submitted current-stats) u1))
        (new-optimized (+ (get total-optimized current-stats) u1))
        (new-avg (/ (+ (* (get average-compression current-stats) (get total-submitted current-stats)) compression) new-total))
    )
        (map-set user-submissions
            { user: user }
            {
                total-submitted: new-total,
                total-optimized: new-optimized,
                average-compression: new-avg,
                last-submission: stacks-block-height
            }
        )
    )
)

;; Public functions
(define-public (submit-prompt (original-text (string-ascii 2000)))
    (let (
        (prompt-id (+ (var-get total-prompts-processed) u1))
        (original-len (len original-text))
    )
        (asserts! (var-get service-enabled) (err u105))
        (asserts! (validate-prompt-length original-text) err-invalid-prompt)
        
        ;; Transfer fee
        (try! (stx-transfer? processing-fee tx-sender contract-owner))
        
        ;; Store initial prompt data
        (map-set prompts
            { prompt-id: prompt-id }
            {
                submitter: tx-sender,
                original-text: original-text,
                optimized-text: "",
                original-length: original-len,
                optimized-length: u0,
                compression-ratio: u0,
                quality-score: u0,
                timestamp: stacks-block-height,
                status: "pending"
            }
        )
        
        ;; Update totals
        (var-set total-prompts-processed prompt-id)
        (var-set total-fees-collected (+ (var-get total-fees-collected) processing-fee))
        
        (ok prompt-id)
    )
)

(define-public (process-prompt 
    (prompt-id uint) 
    (optimized-text (string-ascii 500))
    (hedging-removed uint)
    (filler-removed uint)
    (redundancy-removed uint)
)
    (let (
        (prompt-data (unwrap! (map-get? prompts { prompt-id: prompt-id }) err-prompt-not-found))
        (optimized-len (len optimized-text))
        (original-len (get original-length prompt-data))
        (words-removed (+ hedging-removed (+ filler-removed redundancy-removed)))
        (compression (unwrap! (calculate-compression-ratio original-len optimized-len) (err u106)))
        (quality (calculate-quality-score compression words-removed))
    )
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (is-eq (get status prompt-data) "pending") (err u107))
        (asserts! (> optimized-len u0) err-invalid-prompt)
        
        ;; Update prompt with optimized data
        (map-set prompts
            { prompt-id: prompt-id }
            (merge prompt-data {
                optimized-text: optimized-text,
                optimized-length: optimized-len,
                compression-ratio: compression,
                quality-score: quality,
                status: "completed"
            })
        )
        
        ;; Store processing stats
        (map-set prompt-stats
            { prompt-id: prompt-id }
            {
                words-removed: words-removed,
                hedging-count: hedging-removed,
                filler-count: filler-removed,
                redundancy-count: redundancy-removed
            }
        )
        
        ;; Update user statistics
        (update-user-stats (get submitter prompt-data) compression)
        
        (ok true)
    )
)

(define-public (get-optimized-prompt (prompt-id uint))
    (let (
        (prompt-data (unwrap! (map-get? prompts { prompt-id: prompt-id }) err-prompt-not-found))
    )
        (asserts! 
            (or 
                (is-eq tx-sender (get submitter prompt-data))
                (is-eq tx-sender contract-owner)
            ) 
            err-unauthorized
        )
        (ok (get optimized-text prompt-data))
    )
)

(define-public (toggle-service)
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (var-set service-enabled (not (var-get service-enabled)))
        (ok (var-get service-enabled))
    )
)

(define-public (withdraw-fees (amount uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (<= amount (var-get total-fees-collected)) (err u108))
        (try! (as-contract (stx-transfer? amount tx-sender contract-owner)))
        (var-set total-fees-collected (- (var-get total-fees-collected) amount))
        (ok amount)
    )
)

