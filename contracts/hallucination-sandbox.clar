;; hallucination-sandbox.clar
;; Tests prompts for delusion-prone phrasing that might lead to unreliable AI outputs

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-invalid-prompt (err u201))
(define-constant err-test-not-found (err u202))
(define-constant err-unauthorized (err u203))
(define-constant err-below-threshold (err u204))

;; Risk thresholds
(define-constant max-safe-risk-score u30)
(define-constant high-risk-threshold u60)
(define-constant critical-risk-threshold u80)

;; Validation fee (in microSTX)
(define-constant validation-fee u500000) ;; 0.5 STX

;; Data variables
(define-data-var total-tests-run uint u0)
(define-data-var total-prompts-validated uint u0)
(define-data-var total-prompts-flagged uint u0)
(define-data-var service-active bool true)

;; Data maps
(define-map validation-tests
    { test-id: uint }
    {
        requester: principal,
        prompt-text: (string-ascii 500),
        risk-score: uint,
        safety-rating: (string-ascii 20),
        hallucination-markers: uint,
        ambiguity-markers: uint,
        contradiction-markers: uint,
        passed: bool,
        timestamp: uint,
        notes: (string-ascii 200)
    }
)

(define-map user-test-history
    { user: principal }
    {
        total-tests: uint,
        passed-tests: uint,
        failed-tests: uint,
        average-risk-score: uint,
        last-test: uint
    }
)

(define-map risk-patterns
    { pattern-id: uint }
    {
        pattern-name: (string-ascii 50),
        risk-weight: uint,
        detection-count: uint,
        is-active: bool
    }
)

;; Read-only functions
(define-read-only (get-validation-test (test-id uint))
    (ok (map-get? validation-tests { test-id: test-id }))
)

(define-read-only (get-user-history (user principal))
    (ok (map-get? user-test-history { user: user }))
)

(define-read-only (get-risk-pattern (pattern-id uint))
    (ok (map-get? risk-patterns { pattern-id: pattern-id }))
)

(define-read-only (get-total-tests)
    (ok (var-get total-tests-run))
)

(define-read-only (get-validation-stats)
    (ok {
        total-tests: (var-get total-tests-run),
        validated: (var-get total-prompts-validated),
        flagged: (var-get total-prompts-flagged),
        active: (var-get service-active)
    })
)

(define-read-only (is-safe-prompt (risk-score uint))
    (ok (<= risk-score max-safe-risk-score))
)

(define-read-only (get-safety-rating (risk-score uint))
    (ok (if (<= risk-score max-safe-risk-score)
        "safe"
        (if (<= risk-score high-risk-threshold)
            "moderate"
            (if (<= risk-score critical-risk-threshold)
                "high-risk"
                "critical"
            )
        )
    ))
)

(define-read-only (calculate-risk-score 
    (hallucination-count uint) 
    (ambiguity-count uint) 
    (contradiction-count uint)
)
    (ok (+ (* hallucination-count u15) (+ (* ambiguity-count u10) (* contradiction-count u20))))
)

;; Private functions
(define-private (validate-prompt-text (text (string-ascii 500)))
    (let ((length (len text)))
        (and (>= length u5) (<= length u500))
    )
)

(define-private (determine-pass-status (risk-score uint))
    (<= risk-score max-safe-risk-score)
)

(define-private (update-user-history (user principal) (risk-score uint) (passed bool))
    (let (
        (current-history (default-to
            { total-tests: u0, passed-tests: u0, failed-tests: u0, average-risk-score: u0, last-test: u0 }
            (map-get? user-test-history { user: user })
        ))
        (new-total (+ (get total-tests current-history) u1))
        (new-passed (if passed (+ (get passed-tests current-history) u1) (get passed-tests current-history)))
        (new-failed (if passed (get failed-tests current-history) (+ (get failed-tests current-history) u1)))
        (new-avg (/ (+ (* (get average-risk-score current-history) (get total-tests current-history)) risk-score) new-total))
    )
        (map-set user-test-history
            { user: user }
            {
                total-tests: new-total,
                passed-tests: new-passed,
                failed-tests: new-failed,
                average-risk-score: new-avg,
                last-test: stacks-block-height
            }
        )
    )
)

;; Public functions
(define-public (submit-for-validation (prompt-text (string-ascii 500)))
    (let (
        (test-id (+ (var-get total-tests-run) u1))
    )
        (asserts! (var-get service-active) (err u205))
        (asserts! (validate-prompt-text prompt-text) err-invalid-prompt)
        
        ;; Transfer validation fee
        (try! (stx-transfer? validation-fee tx-sender contract-owner))
        
        ;; Store initial test data
        (map-set validation-tests
            { test-id: test-id }
            {
                requester: tx-sender,
                prompt-text: prompt-text,
                risk-score: u0,
                safety-rating: "pending",
                hallucination-markers: u0,
                ambiguity-markers: u0,
                contradiction-markers: u0,
                passed: false,
                timestamp: stacks-block-height,
                notes: ""
            }
        )
        
        ;; Update total tests
        (var-set total-tests-run test-id)
        
        (ok test-id)
    )
)

(define-public (complete-validation
    (test-id uint)
    (hallucination-count uint)
    (ambiguity-count uint)
    (contradiction-count uint)
    (notes (string-ascii 200))
)
    (let (
        (test-data (unwrap! (map-get? validation-tests { test-id: test-id }) err-test-not-found))
        (risk-score (unwrap! (calculate-risk-score hallucination-count ambiguity-count contradiction-count) (err u206)))
        (safety-rating (unwrap! (get-safety-rating risk-score) (err u207)))
        (passed (determine-pass-status risk-score))
    )
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (is-eq (get safety-rating test-data) "pending") (err u208))
        
        ;; Update test with results
        (map-set validation-tests
            { test-id: test-id }
            (merge test-data {
                risk-score: risk-score,
                safety-rating: safety-rating,
                hallucination-markers: hallucination-count,
                ambiguity-markers: ambiguity-count,
                contradiction-markers: contradiction-count,
                passed: passed,
                notes: notes
            })
        )
        
        ;; Update statistics
        (if passed
            (var-set total-prompts-validated (+ (var-get total-prompts-validated) u1))
            (var-set total-prompts-flagged (+ (var-get total-prompts-flagged) u1))
        )
        
        ;; Update user history
        (update-user-history (get requester test-data) risk-score passed)
        
        (ok { passed: passed, risk-score: risk-score, rating: safety-rating })
    )
)

(define-public (register-risk-pattern
    (pattern-id uint)
    (pattern-name (string-ascii 50))
    (risk-weight uint)
)
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (map-set risk-patterns
            { pattern-id: pattern-id }
            {
                pattern-name: pattern-name,
                risk-weight: risk-weight,
                detection-count: u0,
                is-active: true
            }
        )
        (ok true)
    )
)

(define-public (increment-pattern-detection (pattern-id uint))
    (let (
        (pattern-data (unwrap! (map-get? risk-patterns { pattern-id: pattern-id }) (err u209)))
    )
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (map-set risk-patterns
            { pattern-id: pattern-id }
            (merge pattern-data {
                detection-count: (+ (get detection-count pattern-data) u1)
            })
        )
        (ok true)
    )
)

(define-public (toggle-service)
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (var-set service-active (not (var-get service-active)))
        (ok (var-get service-active))
    )
)

(define-public (get-test-result (test-id uint))
    (let (
        (test-data (unwrap! (map-get? validation-tests { test-id: test-id }) err-test-not-found))
    )
        (asserts!
            (or
                (is-eq tx-sender (get requester test-data))
                (is-eq tx-sender contract-owner)
            )
            err-unauthorized
        )
        (ok {
            passed: (get passed test-data),
            risk-score: (get risk-score test-data),
            safety-rating: (get safety-rating test-data)
        })
    )
)

