;; Factoring Rate Optimizer Smart Contract
;; Optimizes factoring rates, matches invoices with factors, calculates advance rates,
;; manages collections, and maximizes cash flow benefits

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-UNAUTHORIZED (err u200))
(define-constant ERR-INVOICE-NOT-FOUND (err u201))
(define-constant ERR-FACTOR-NOT-FOUND (err u202))
(define-constant ERR-INVALID-RATE (err u203))
(define-constant ERR-INVALID-AMOUNT (err u204))
(define-constant ERR-INSUFFICIENT-FUNDS (err u205))
(define-constant ERR-ALREADY-FACTORED (err u206))
(define-constant ERR-INVALID-BID (err u207))
(define-constant ERR-COLLECTION-FAILED (err u208))

;; Rate and fee constants
(define-constant MIN-FACTORING-RATE u100) ;; 1.00%
(define-constant MAX-FACTORING-RATE u2000) ;; 20.00%
(define-constant MIN-ADVANCE-RATE u7000) ;; 70%
(define-constant MAX-ADVANCE-RATE u9500) ;; 95%
(define-constant PLATFORM-FEE-RATE u50) ;; 0.50%
(define-constant MIN-BID-INCREMENT u10) ;; 0.10%

;; Data structures
(define-map factoring-providers
    { provider: principal }
    {
        name: (string-ascii 64),
        total-factored: uint,
        success-rate: uint,
        available-funds: uint,
        min-invoice-amount: uint,
        max-invoice-amount: uint,
        preferred-industries: (list 10 (string-ascii 32)),
        active: bool,
        last-updated: uint
    }
)

(define-map factoring-bids
    { invoice-id: uint, provider: principal }
    {
        factoring-rate: uint,
        advance-rate: uint,
        advance-amount: uint,
        bid-timestamp: uint,
        expires-at: uint,
        status: (string-ascii 16) ;; "active", "accepted", "rejected", "expired"
    }
)

(define-map factored-invoices
    { invoice-id: uint }
    {
        provider: principal,
        seller: principal,
        original-amount: uint,
        advance-amount: uint,
        factoring-rate: uint,
        factoring-fee: uint,
        platform-fee: uint,
        factored-date: uint,
        collection-due-date: uint,
        status: (string-ascii 16), ;; "active", "collected", "defaulted"
        collection-attempts: uint
    }
)

(define-map collection-records
    { invoice-id: uint }
    {
        collected-amount: uint,
        collection-date: uint,
        collection-method: (string-ascii 32),
        collector: principal,
        outstanding-balance: uint
    }
)

(define-map cash-flow-optimization
    { seller: principal }
    {
        total-invoices-factored: uint,
        total-advance-received: uint,
        average-factoring-rate: uint,
        cash-flow-improvement: uint,
        last-factoring-date: uint
    }
)

;; Data variables
(define-data-var total-factoring-volume uint u0)
(define-data-var total-platform-fees uint u0)
(define-data-var active-factoring-providers uint u0)
(define-data-var marketplace-success-rate uint u9500) ;; 95%

;; Authorization functions
(define-private (is-contract-owner)
    (is-eq tx-sender CONTRACT-OWNER)
)

(define-private (is-registered-provider)
    (match (map-get? factoring-providers { provider: tx-sender })
        provider-data (get active provider-data)
        false
    )
)

;; Core factoring functions
(define-public (register-factoring-provider
    (name (string-ascii 64))
    (available-funds uint)
    (min-amount uint)
    (max-amount uint)
    (industries (list 10 (string-ascii 32)))
)
    (begin
        (asserts! (> available-funds u0) ERR-INVALID-AMOUNT)
        (asserts! (> max-amount min-amount) ERR-INVALID-AMOUNT)
        
        (map-set factoring-providers
            { provider: tx-sender }
            {
                name: name,
                total-factored: u0,
                success-rate: u0,
                available-funds: available-funds,
                min-invoice-amount: min-amount,
                max-invoice-amount: max-amount,
                preferred-industries: industries,
                active: true,
                last-updated: block-height
            }
        )
        
        (var-set active-factoring-providers (+ (var-get active-factoring-providers) u1))
        
        (ok true)
    )
)

(define-public (submit-factoring-bid
    (invoice-id uint)
    (factoring-rate uint)
    (advance-rate uint)
    (expires-in-blocks uint)
)
    (begin
        (asserts! (is-registered-provider) ERR-UNAUTHORIZED)
        (asserts! (and (>= factoring-rate MIN-FACTORING-RATE) 
                      (<= factoring-rate MAX-FACTORING-RATE)) ERR-INVALID-RATE)
        (asserts! (and (>= advance-rate MIN-ADVANCE-RATE) 
                      (<= advance-rate MAX-ADVANCE-RATE)) ERR-INVALID-RATE)
        
        ;; Check if invoice exists and is not already factored
        (asserts! (is-none (map-get? factored-invoices { invoice-id: invoice-id })) ERR-ALREADY-FACTORED)
        
        (let (
            (provider-data (unwrap-panic (map-get? factoring-providers { provider: tx-sender })))
            (invoice-amount (get-invoice-amount-from-verification-engine invoice-id))
            (advance-amount (/ (* invoice-amount advance-rate) u10000))
        )
            ;; Check provider has sufficient funds
            (asserts! (>= (get available-funds provider-data) advance-amount) ERR-INSUFFICIENT-FUNDS)
            
            ;; Check invoice amount is within provider's range
            (asserts! (and (>= invoice-amount (get min-invoice-amount provider-data))
                          (<= invoice-amount (get max-invoice-amount provider-data))) ERR-INVALID-AMOUNT)
            
            ;; Store the bid
            (map-set factoring-bids
                { invoice-id: invoice-id, provider: tx-sender }
                {
                    factoring-rate: factoring-rate,
                    advance-rate: advance-rate,
                    advance-amount: advance-amount,
                    bid-timestamp: block-height,
                    expires-at: (+ block-height expires-in-blocks),
                    status: "active"
                }
            )
            
            (ok advance-amount)
        )
    )
)

(define-public (accept-factoring-bid (invoice-id uint) (provider principal))
    (let (
        (bid-data (unwrap! (map-get? factoring-bids { invoice-id: invoice-id, provider: provider }) ERR-INVALID-BID))
        (invoice-amount (get-invoice-amount-from-verification-engine invoice-id))
    )
        ;; Verify bid is still active and not expired
        (asserts! (is-eq (get status bid-data) "active") ERR-INVALID-BID)
        (asserts! (< block-height (get expires-at bid-data)) ERR-INVALID-BID)
        
        (let (
            (advance-amount (get advance-amount bid-data))
            (factoring-rate (get factoring-rate bid-data))
            (factoring-fee (/ (* invoice-amount factoring-rate) u10000))
            (platform-fee (/ (* invoice-amount PLATFORM-FEE-RATE) u10000))
            (collection-due-date (+ block-height u4320)) ;; 30 days in blocks
        )
            ;; Update bid status to accepted
            (map-set factoring-bids
                { invoice-id: invoice-id, provider: provider }
                (merge bid-data { status: "accepted" })
            )
            
            ;; Record the factored invoice
            (map-set factored-invoices
                { invoice-id: invoice-id }
                {
                    provider: provider,
                    seller: tx-sender,
                    original-amount: invoice-amount,
                    advance-amount: advance-amount,
                    factoring-rate: factoring-rate,
                    factoring-fee: factoring-fee,
                    platform-fee: platform-fee,
                    factored-date: block-height,
                    collection-due-date: collection-due-date,
                    status: "active",
                    collection-attempts: u0
                }
            )
            
            ;; Update provider funds
            (update-provider-funds provider advance-amount false)
            
            ;; Update cash flow optimization data
            (update-cash-flow-optimization tx-sender invoice-amount advance-amount factoring-rate)
            
            ;; Update global statistics
            (var-set total-factoring-volume (+ (var-get total-factoring-volume) advance-amount))
            (var-set total-platform-fees (+ (var-get total-platform-fees) platform-fee))
            
            (ok advance-amount)
        )
    )
)

(define-public (optimize-factoring-rate (invoice-id uint))
    (let (
        (invoice-amount (get-invoice-amount-from-verification-engine invoice-id))
        (risk-score (get-collection-risk-from-verification-engine invoice-id))
    )
        (let (
            (base-rate u500) ;; 5.00% base rate
            (risk-adjustment (* risk-score u10)) ;; Risk multiplier
            (amount-discount (calculate-amount-discount invoice-amount))
            (market-adjustment (calculate-market-adjustment))
            (optimized-rate (+ base-rate risk-adjustment (- amount-discount) market-adjustment))
        )
            ;; Ensure rate stays within bounds
            (let (
                (final-rate (if (< optimized-rate MIN-FACTORING-RATE)
                               MIN-FACTORING-RATE
                               (if (> optimized-rate MAX-FACTORING-RATE)
                                  MAX-FACTORING-RATE
                                  optimized-rate)))
            )
                (ok {
                    recommended-rate: final-rate,
                    risk-adjustment: risk-adjustment,
                    amount-discount: amount-discount,
                    market-factor: market-adjustment
                })
            )
        )
    )
)

(define-public (match-invoice-factors (invoice-id uint))
    (let (
        (invoice-amount (get-invoice-amount-from-verification-engine invoice-id))
        (risk-score (get-collection-risk-from-verification-engine invoice-id))
    )
        ;; Find suitable factoring providers
        (ok (filter-suitable-providers invoice-amount risk-score))
    )
)

(define-public (calculate-advance-rate (invoice-id uint) (risk-score uint))
    (let (
        (base-advance-rate u8500) ;; 85% base
        (risk-reduction (* risk-score u5)) ;; Reduce by 5% per risk point
        (calculated-rate (if (> risk-reduction base-advance-rate)
                            MIN-ADVANCE-RATE
                            (- base-advance-rate risk-reduction)))
    )
        ;; Ensure rate stays within bounds
        (let (
            (final-rate (if (< calculated-rate MIN-ADVANCE-RATE)
                           MIN-ADVANCE-RATE
                           (if (> calculated-rate MAX-ADVANCE-RATE)
                              MAX-ADVANCE-RATE
                              calculated-rate)))
        )
            (ok final-rate)
        )
    )
)

(define-public (manage-collections (invoice-id uint))
    (begin
        (asserts! (or (is-contract-owner) (is-registered-provider)) ERR-UNAUTHORIZED)
        
        (match (map-get? factored-invoices { invoice-id: invoice-id })
            invoice-data
            (let (
                (collection-due (get collection-due-date invoice-data))
                (current-status (get status invoice-data))
            )
                ;; Check if collection is due
                (if (and (is-eq current-status "active") (> block-height collection-due))
                    (begin
                        ;; Initiate collection process
                        (map-set factored-invoices
                            { invoice-id: invoice-id }
                            (merge invoice-data {
                                collection-attempts: (+ (get collection-attempts invoice-data) u1)
                            })
                        )
                        
                        ;; Record collection attempt
                        (map-set collection-records
                            { invoice-id: invoice-id }
                            {
                                collected-amount: u0,
                                collection-date: block-height,
                                collection-method: "automated",
                                collector: tx-sender,
                                outstanding-balance: (get original-amount invoice-data)
                            }
                        )
                        
                        (ok "collection-initiated")
                    )
                    (ok "no-collection-needed")
                )
            )
            ERR-INVOICE-NOT-FOUND
        )
    )
)

(define-public (maximize-cash-flow (seller principal))
    (match (map-get? cash-flow-optimization { seller: seller })
        optimization-data
        (let (
            (total-factored (get total-invoices-factored optimization-data))
            (avg-rate (get average-factoring-rate optimization-data))
            (improvement (get cash-flow-improvement optimization-data))
        )
            (ok {
                current-optimization: {
                    total-factored: total-factored,
                    avg-rate: avg-rate,
                    improvement: improvement
                },
                recommendations: (generate-cash-flow-recommendations seller optimization-data)
            })
        )
        (ok {
            current-optimization: {
                total-factored: u0,
                avg-rate: u0,
                improvement: u0
            },
            recommendations: (list "Start factoring invoices to improve cash flow")
        })
    )
)

;; Helper functions
(define-private (calculate-amount-discount (amount uint))
    (if (>= amount u100000000) u100    ;; $1M+ gets 1% discount
        (if (>= amount u10000000) u50  ;; $100K+ gets 0.5% discount
           (if (>= amount u1000000) u25 u0))) ;; $10K+ gets 0.25% discount
)

(define-private (calculate-market-adjustment)
    (let (
        (active-providers (var-get active-factoring-providers))
        (market-competition (if (> active-providers u10) u50 ;; High competition = lower rates
                              (if (> active-providers u5) u0 u50))) ;; Low competition = higher rates
    )
        market-competition
    )
)

(define-private (filter-suitable-providers (amount uint) (risk uint))
    ;; Simplified implementation - returns a list of suitable provider criteria
    (list
        { min-amount: u1000, max-amount: u1000000, max-risk: u30 }
        { min-amount: u10000, max-amount: u5000000, max-risk: u50 }
        { min-amount: u50000, max-amount: u10000000, max-risk: u70 }
    )
)

(define-private (generate-cash-flow-recommendations (seller principal) (data {total-invoices-factored: uint, total-advance-received: uint, average-factoring-rate: uint, cash-flow-improvement: uint, last-factoring-date: uint}))
    (let (
        (avg-rate (get average-factoring-rate data))
    )
        (if (> avg-rate u1000) ;; If average rate is above 10%
            (list "Consider negotiating lower rates" "Improve debtor creditworthiness")
            (list "Current rates are competitive" "Consider factoring more invoices")
        )
    )
)

(define-private (update-provider-funds (provider principal) (amount uint) (add bool))
    (match (map-get? factoring-providers { provider: provider })
        provider-data
        (let (
            (current-funds (get available-funds provider-data))
            (new-funds (if add 
                          (+ current-funds amount)
                          (if (>= current-funds amount)
                             (- current-funds amount)
                             u0)))
        )
            (map-set factoring-providers
                { provider: provider }
                (merge provider-data {
                    available-funds: new-funds,
                    last-updated: block-height
                })
            )
        )
        false
    )
)

(define-private (update-cash-flow-optimization (seller principal) (invoice-amount uint) (advance-amount uint) (rate uint))
    (let (
        (current-data (default-to
            {
                total-invoices-factored: u0,
                total-advance-received: u0,
                average-factoring-rate: u0,
                cash-flow-improvement: u0,
                last-factoring-date: u0
            }
            (map-get? cash-flow-optimization { seller: seller })
        ))
        (new-total-factored (+ (get total-invoices-factored current-data) u1))
        (new-total-advance (+ (get total-advance-received current-data) advance-amount))
        (new-avg-rate (/ (+ (* (get average-factoring-rate current-data) (get total-invoices-factored current-data)) rate)
                         new-total-factored))
        (improvement-amount (- advance-amount (/ (* invoice-amount rate) u10000)))
    )
        (map-set cash-flow-optimization
            { seller: seller }
            {
                total-invoices-factored: new-total-factored,
                total-advance-received: new-total-advance,
                average-factoring-rate: new-avg-rate,
                cash-flow-improvement: (+ (get cash-flow-improvement current-data) improvement-amount),
                last-factoring-date: block-height
            }
        )
    )
)

;; Mock functions for external contract calls (would be replaced with actual contract calls)
(define-private (get-invoice-amount-from-verification-engine (invoice-id uint))
    u50000 ;; Mock $500 invoice amount
)

(define-private (get-collection-risk-from-verification-engine (invoice-id uint))
    u25 ;; Mock 25% collection risk
)

;; Administrative functions
(define-public (update-platform-fee (new-fee-rate uint))
    (begin
        (asserts! (is-contract-owner) ERR-UNAUTHORIZED)
        (asserts! (<= new-fee-rate u500) ERR-INVALID-RATE) ;; Max 5% platform fee
        ;; Would update platform fee constant if Clarity supported this
        (ok true)
    )
)

(define-public (deactivate-provider (provider principal))
    (begin
        (asserts! (is-contract-owner) ERR-UNAUTHORIZED)
        
        (match (map-get? factoring-providers { provider: provider })
            provider-data
            (begin
                (map-set factoring-providers
                    { provider: provider }
                    (merge provider-data { active: false })
                )
                (var-set active-factoring-providers (- (var-get active-factoring-providers) u1))
                (ok true)
            )
            ERR-FACTOR-NOT-FOUND
        )
    )
)

;; Read-only functions
(define-read-only (get-factoring-provider (provider principal))
    (map-get? factoring-providers { provider: provider })
)

(define-read-only (get-factoring-bid (invoice-id uint) (provider principal))
    (map-get? factoring-bids { invoice-id: invoice-id, provider: provider })
)

(define-read-only (get-factored-invoice (invoice-id uint))
    (map-get? factored-invoices { invoice-id: invoice-id })
)

(define-read-only (get-collection-record (invoice-id uint))
    (map-get? collection-records { invoice-id: invoice-id })
)

(define-read-only (get-cash-flow-optimization (seller principal))
    (map-get? cash-flow-optimization { seller: seller })
)

(define-read-only (get-marketplace-stats)
    {
        total-volume: (var-get total-factoring-volume),
        platform-fees: (var-get total-platform-fees),
        active-providers: (var-get active-factoring-providers),
        success-rate: (var-get marketplace-success-rate)
    }
)


;; title: factoring-rate-optimizer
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

