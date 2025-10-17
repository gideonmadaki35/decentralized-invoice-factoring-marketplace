;; Invoice Verification Engine Smart Contract
;; Handles invoice authenticity verification, debtor credit assessment,
;; collection risk analysis, and factoring eligibility validation

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-UNAUTHORIZED (err u100))
(define-constant ERR-INVALID-INVOICE (err u101))
(define-constant ERR-INVOICE-EXISTS (err u102))
(define-constant ERR-INVOICE-NOT-FOUND (err u103))
(define-constant ERR-INVALID-AMOUNT (err u104))
(define-constant ERR-INVALID-DEBTOR (err u105))
(define-constant ERR-VERIFICATION-FAILED (err u106))
(define-constant ERR-INSUFFICIENT-CREDIT-SCORE (err u107))

;; Minimum credit score for factoring eligibility
(define-constant MIN-CREDIT-SCORE u600)
(define-constant MAX-COLLECTION-RISK u50) ;; 50% max risk
(define-constant MIN-INVOICE-AMOUNT u1000) ;; $10.00 minimum
(define-constant MAX-INVOICE-AGE u90) ;; 90 days maximum age

;; Data structures
(define-map invoices
    { invoice-id: uint }
    {
        seller: principal,
        debtor: principal,
        amount: uint,
        due-date: uint,
        creation-date: uint,
        invoice-terms: (string-ascii 256),
        is-verified: bool,
        verification-score: uint,
        collection-risk: uint,
        factoring-eligible: bool
    }
)

(define-map debtor-credit-profiles
    { debtor: principal }
    {
        credit-score: uint,
        payment-history-score: uint,
        total-invoices-paid: uint,
        total-invoices-defaulted: uint,
        average-payment-delay: uint,
        last-updated: uint
    }
)

(define-map payment-history
    { invoice-id: uint }
    {
        paid: bool,
        payment-date: uint,
        payment-amount: uint,
        days-late: uint,
        dispute-raised: bool
    }
)

(define-map verification-agents
    { agent: principal }
    {
        authorized: bool,
        verification-count: uint,
        success-rate: uint
    }
)

;; Data variables
(define-data-var next-invoice-id uint u1)
(define-data-var total-verified-invoices uint u0)
(define-data-var total-verification-failures uint u0)

;; Authorization functions
(define-private (is-contract-owner)
    (is-eq tx-sender CONTRACT-OWNER)
)

(define-private (is-authorized-agent)
    (match (map-get? verification-agents { agent: tx-sender })
        agent-data (get authorized agent-data)
        false
    )
)

;; Core verification functions
(define-public (verify-invoice 
    (seller principal) 
    (debtor principal) 
    (amount uint) 
    (due-date uint) 
    (invoice-terms (string-ascii 256))
)
    (let (
        (invoice-id (var-get next-invoice-id))
        (current-block-height block-height)
        (invoice-age (if (> current-block-height due-date) 
                         (- current-block-height due-date) 
                         u0))
    )
        ;; Validate input parameters
        (asserts! (>= amount MIN-INVOICE-AMOUNT) ERR-INVALID-AMOUNT)
        (asserts! (> due-date current-block-height) ERR-INVALID-INVOICE)
        (asserts! (<= invoice-age MAX-INVOICE-AGE) ERR-INVALID-INVOICE)
        (asserts! (not (is-eq seller debtor)) ERR-INVALID-DEBTOR)
        
        ;; Check if invoice already exists
        (asserts! (is-none (map-get? invoices { invoice-id: invoice-id })) ERR-INVOICE-EXISTS)
        
        ;; Perform verification checks
        (let (
            (verification-score (calculate-verification-score amount due-date invoice-terms))
            (debtor-credit (get-or-create-debtor-credit debtor))
            (collection-risk (calculate-collection-risk debtor verification-score))
            (is-eligible (and 
                            (>= verification-score u70)
                            (>= (get credit-score debtor-credit) MIN-CREDIT-SCORE)
                            (<= collection-risk MAX-COLLECTION-RISK)
                         ))
        )
            ;; Store invoice data
            (map-set invoices 
                { invoice-id: invoice-id }
                {
                    seller: seller,
                    debtor: debtor,
                    amount: amount,
                    due-date: due-date,
                    creation-date: current-block-height,
                    invoice-terms: invoice-terms,
                    is-verified: (>= verification-score u70),
                    verification-score: verification-score,
                    collection-risk: collection-risk,
                    factoring-eligible: is-eligible
                }
            )
            
            ;; Update counters
            (var-set next-invoice-id (+ invoice-id u1))
            (if (>= verification-score u70)
                (var-set total-verified-invoices (+ (var-get total-verified-invoices) u1))
                (var-set total-verification-failures (+ (var-get total-verification-failures) u1))
            )
            
            (ok invoice-id)
        )
    )
)

(define-public (assess-debtor-credit (debtor principal))
    (begin
        (asserts! (or (is-contract-owner) (is-authorized-agent)) ERR-UNAUTHORIZED)
        
        (let (
            (current-profile (default-to
                {
                    credit-score: u500,
                    payment-history-score: u0,
                    total-invoices-paid: u0,
                    total-invoices-defaulted: u0,
                    average-payment-delay: u0,
                    last-updated: u0
                }
                (map-get? debtor-credit-profiles { debtor: debtor })
            ))
            (new-credit-score (calculate-credit-score debtor))
            (payment-score (calculate-payment-history-score debtor))
        )
            (map-set debtor-credit-profiles
                { debtor: debtor }
                (merge current-profile {
                    credit-score: new-credit-score,
                    payment-history-score: payment-score,
                    last-updated: block-height
                })
            )
            
            (ok new-credit-score)
        )
    )
)

(define-read-only (calculate-collection-risk (debtor principal) (verification-score uint))
    (let (
        (debtor-profile (get-or-create-debtor-credit debtor))
        (credit-score (get credit-score debtor-profile))
        (payment-history-score (get payment-history-score debtor-profile))
        (default-rate (if (> (get total-invoices-paid debtor-profile) u0)
                         (/ (* (get total-invoices-defaulted debtor-profile) u100) 
                            (get total-invoices-paid debtor-profile))
                         u20)) ;; Default 20% risk for new debtors
    )
        ;; Calculate risk based on multiple factors
        (let (
            (credit-risk (if (>= credit-score u750) u10
                           (if (>= credit-score u650) u20
                              (if (>= credit-score u550) u35 u50))))
            (history-risk (if (>= payment-history-score u80) u5
                            (if (>= payment-history-score u60) u15
                               (if (>= payment-history-score u40) u25 u40))))
            (verification-risk (if (>= verification-score u90) u5
                                 (if (>= verification-score u70) u15 u30)))
            (total-risk (/ (+ credit-risk history-risk verification-risk default-rate) u4))
        )
            (if (> total-risk u100) u100 total-risk)
        )
    )
)

(define-public (track-payment-history (invoice-id uint) (payment-amount uint) (days-late uint))
    (begin
        (asserts! (or (is-contract-owner) (is-authorized-agent)) ERR-UNAUTHORIZED)
        
        (match (map-get? invoices { invoice-id: invoice-id })
            invoice-data
            (let (
                (debtor (get debtor invoice-data))
                (invoice-amount (get amount invoice-data))
                (is-full-payment (>= payment-amount invoice-amount))
            )
                ;; Record payment history
                (map-set payment-history
                    { invoice-id: invoice-id }
                    {
                        paid: is-full-payment,
                        payment-date: block-height,
                        payment-amount: payment-amount,
                        days-late: days-late,
                        dispute-raised: false
                    }
                )
                
                ;; Update debtor credit profile
                (update-debtor-payment-record debtor is-full-payment days-late)
                
                (ok true)
            )
            ERR-INVOICE-NOT-FOUND
        )
    )
)

(define-public (validate-factoring-eligibility (invoice-id uint))
    (match (map-get? invoices { invoice-id: invoice-id })
        invoice-data
        (let (
            (verification-score (get verification-score invoice-data))
            (collection-risk (get collection-risk invoice-data))
            (debtor (get debtor invoice-data))
            (debtor-profile (get-or-create-debtor-credit debtor))
        )
            (ok {
                eligible: (and
                           (>= verification-score u70)
                           (<= collection-risk MAX-COLLECTION-RISK)
                           (>= (get credit-score debtor-profile) MIN-CREDIT-SCORE)
                          ),
                verification-score: verification-score,
                collection-risk: collection-risk,
                credit-score: (get credit-score debtor-profile)
            })
        )
        ERR-INVOICE-NOT-FOUND
    )
)

;; Helper functions
(define-private (calculate-verification-score (amount uint) (due-date uint) (terms (string-ascii 256)))
    (let (
        (amount-score (if (>= amount u100000) u30 ;; $1000+
                        (if (>= amount u10000) u25   ;; $100+
                           (if (>= amount u5000) u20 u15))))  ;; Less than $50
        (term-score (if (> (len terms) u50) u25 u15))
        (date-score (if (> due-date (+ block-height u720)) u25 ;; 30+ days
                       (if (> due-date (+ block-height u360)) u20 u10))) ;; 15+ days
        (base-score u20)
    )
        (+ base-score amount-score term-score date-score)
    )
)

(define-private (calculate-credit-score (debtor principal))
    (let (
        (profile (get-or-create-debtor-credit debtor))
        (payment-ratio (if (> (get total-invoices-paid profile) u0)
                         (/ (* (get total-invoices-paid profile) u100) 
                            (+ (get total-invoices-paid profile) (get total-invoices-defaulted profile)))
                         u0))
        (base-score u500)
    )
        (+ base-score 
           (* payment-ratio u3) ;; Up to 300 points for perfect payment
           (if (<= (get average-payment-delay profile) u5) u100 u0) ;; Bonus for prompt payment
        )
    )
)

(define-private (calculate-payment-history-score (debtor principal))
    (let (
        (profile (get-or-create-debtor-credit debtor))
        (total-invoices (+ (get total-invoices-paid profile) (get total-invoices-defaulted profile)))
    )
        (if (> total-invoices u0)
            (/ (* (get total-invoices-paid profile) u100) total-invoices)
            u50 ;; Default score for new debtors
        )
    )
)

(define-private (get-or-create-debtor-credit (debtor principal))
    (default-to
        {
            credit-score: u500,
            payment-history-score: u50,
            total-invoices-paid: u0,
            total-invoices-defaulted: u0,
            average-payment-delay: u0,
            last-updated: block-height
        }
        (map-get? debtor-credit-profiles { debtor: debtor })
    )
)

(define-private (update-debtor-payment-record (debtor principal) (paid bool) (days-late uint))
    (let (
        (current-profile (get-or-create-debtor-credit debtor))
    )
        (map-set debtor-credit-profiles
            { debtor: debtor }
            (merge current-profile {
                total-invoices-paid: (if paid 
                                      (+ (get total-invoices-paid current-profile) u1)
                                      (get total-invoices-paid current-profile)),
                total-invoices-defaulted: (if (not paid)
                                           (+ (get total-invoices-defaulted current-profile) u1)
                                           (get total-invoices-defaulted current-profile)),
                average-payment-delay: (calculate-new-average-delay 
                                        (get average-payment-delay current-profile)
                                        days-late
                                        (+ (get total-invoices-paid current-profile) 
                                           (get total-invoices-defaulted current-profile))),
                last-updated: block-height
            })
        )
    )
)

(define-private (calculate-new-average-delay (current-avg uint) (new-delay uint) (total-count uint))
    (if (> total-count u0)
        (/ (+ (* current-avg total-count) new-delay) (+ total-count u1))
        new-delay
    )
)

;; Administrative functions
(define-public (authorize-verification-agent (agent principal))
    (begin
        (asserts! (is-contract-owner) ERR-UNAUTHORIZED)
        
        (map-set verification-agents
            { agent: agent }
            {
                authorized: true,
                verification-count: u0,
                success-rate: u0
            }
        )
        
        (ok true)
    )
)

;; Read-only functions
(define-read-only (get-invoice (invoice-id uint))
    (map-get? invoices { invoice-id: invoice-id })
)

(define-read-only (get-debtor-credit (debtor principal))
    (map-get? debtor-credit-profiles { debtor: debtor })
)

(define-read-only (get-payment-history (invoice-id uint))
    (map-get? payment-history { invoice-id: invoice-id })
)

(define-read-only (get-verification-stats)
    {
        total-verified: (var-get total-verified-invoices),
        total-failures: (var-get total-verification-failures),
        next-id: (var-get next-invoice-id)
    }
)


;; title: invoice-verification-engine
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

