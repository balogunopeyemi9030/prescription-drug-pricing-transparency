;; title: drug-pricer
;; version: 1.0.0
;; summary: Healthcare prescription drug pricing transparency platform
;; description: Track real-time prescription prices across pharmacies with insurance optimization and generic alternatives

;; Error constants
(define-constant ERR-NOT-AUTHORIZED (err u401))
(define-constant ERR-DRUG-NOT-FOUND (err u404))
(define-constant ERR-INVALID-PRICE (err u400))
(define-constant ERR-PHARMACY-NOT-FOUND (err u405))
(define-constant ERR-INSURANCE-NOT-FOUND (err u406))
(define-constant ERR-INVALID-NDC (err u407))
(define-constant ERR-PRICE-TOO-OLD (err u408))
(define-constant ERR-DUPLICATE-ENTRY (err u409))

;; Contract constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant MAX-PRICE-AGE u144) ;; ~24 hours in blocks
(define-constant MIN-DRUG-PRICE u1) ;; Minimum price in micro-STX
(define-constant MAX-SAVINGS-PERCENTAGE u9900) ;; 99% max savings

;; Data variables
(define-data-var next-drug-id uint u1)
(define-data-var next-pharmacy-id uint u1)
(define-data-var next-insurance-id uint u1)
(define-data-var platform-active bool true)

;; Drug information structure
(define-map drugs
  uint
  {
    ndc-code: (string-ascii 11), ;; National Drug Code
    brand-name: (string-utf8 100),
    generic-name: (string-utf8 100),
    strength: (string-utf8 50),
    dosage-form: (string-utf8 50), ;; tablet, capsule, liquid, etc.
    manufacturer: (string-utf8 100),
    therapeutic-class: (string-utf8 100),
    created-at: uint
  }
)

;; Pharmacy network data
(define-map pharmacies
  uint
  {
    name: (string-utf8 100),
    address: (string-utf8 200),
    phone: (string-ascii 15),
    network-type: (string-ascii 20), ;; "chain", "independent", "online"
    verified: bool,
    created-at: uint
  }
)

;; Real-time pricing data
(define-map drug-prices
  { drug-id: uint, pharmacy-id: uint }
  {
    price: uint, ;; Price in micro-STX equivalent
    quantity: uint, ;; Quantity for price (e.g., 30 tablets)
    last-updated: uint,
    in-stock: bool,
    verified: bool
  }
)

;; Insurance benefit structures
(define-map insurance-plans
  uint
  {
    plan-name: (string-utf8 100),
    provider: (string-utf8 100),
    copay-generic: uint,
    copay-brand: uint,
    deductible: uint,
    coverage-percentage: uint, ;; Percentage covered after deductible
    formulary-tier: (string-ascii 10), ;; "tier1", "tier2", "tier3", "specialty"
    active: bool
  }
)

;; Generic drug mappings for alternatives
(define-map generic-alternatives
  uint ;; brand drug-id
  {
    generic-drug-id: uint,
    bioequivalence: bool,
    average-savings: uint, ;; Percentage savings (basis points)
    fda-approved: bool
  }
)

;; Price history for trend analysis
(define-map price-history
  { drug-id: uint, timestamp: uint }
  {
    average-price: uint,
    lowest-price: uint,
    highest-price: uint,
    pharmacy-count: uint
  }
)

;; User saved medications tracking
(define-map user-medications
  { user: principal, drug-id: uint }
  {
    dosage: (string-utf8 50),
    quantity-monthly: uint,
    preferred-pharmacy: uint,
    insurance-id: (optional uint),
    price-alert-threshold: uint
  }
)

;; Private functions

(define-private (calculate-insurance-cost (base-price uint) (insurance-id uint) (is-generic bool))
  (match (map-get? insurance-plans insurance-id)
    insurance-plan
      (let (
        (copay (if is-generic (get copay-generic insurance-plan) (get copay-brand insurance-plan)))
        (coverage-pct (get coverage-percentage insurance-plan))
        (after-deductible (if (> base-price (get deductible insurance-plan))
          (- base-price (get deductible insurance-plan))
          u0
        ))
        (insurance-covered (/ (* after-deductible coverage-pct) u10000))
        (patient-responsibility (- base-price insurance-covered))
      )
        (if (< copay patient-responsibility) copay patient-responsibility)
      )
    base-price
  )
)

(define-private (validate-ndc-code (ndc (string-ascii 11)))
  (and
    (>= (len ndc) u10)
    (<= (len ndc) u11)
  )
)

(define-private (calculate-savings-percentage (original-price uint) (new-price uint))
  (if (> original-price u0)
    (/ (* (- original-price new-price) u10000) original-price)
    u0
  )
)

;; Public functions

;; Register a new drug in the system
(define-public (register-drug
    (ndc-code (string-ascii 11))
    (brand-name (string-utf8 100))
    (generic-name (string-utf8 100))
    (strength (string-utf8 50))
    (dosage-form (string-utf8 50))
    (manufacturer (string-utf8 100))
    (therapeutic-class (string-utf8 100))
  )
  (let (
    (drug-id (var-get next-drug-id))
  )
    (asserts! (var-get platform-active) ERR-NOT-AUTHORIZED)
    (asserts! (validate-ndc-code ndc-code) ERR-INVALID-NDC)
    
    (map-set drugs drug-id
      {
        ndc-code: ndc-code,
        brand-name: brand-name,
        generic-name: generic-name,
        strength: strength,
        dosage-form: dosage-form,
        manufacturer: manufacturer,
        therapeutic-class: therapeutic-class,
        created-at: stacks-block-height
      }
    )
    
    (var-set next-drug-id (+ drug-id u1))
    (ok drug-id)
  )
)

;; Register a pharmacy in the network
(define-public (register-pharmacy
    (name (string-utf8 100))
    (address (string-utf8 200))
    (phone (string-ascii 15))
    (network-type (string-ascii 20))
  )
  (let (
    (pharmacy-id (var-get next-pharmacy-id))
  )
    (asserts! (var-get platform-active) ERR-NOT-AUTHORIZED)
    
    (map-set pharmacies pharmacy-id
      {
        name: name,
        address: address,
        phone: phone,
        network-type: network-type,
        verified: false,
        created-at: stacks-block-height
      }
    )
    
    (var-set next-pharmacy-id (+ pharmacy-id u1))
    (ok pharmacy-id)
  )
)

;; Update drug pricing from pharmacy
(define-public (update-drug-price
    (drug-id uint)
    (pharmacy-id uint)
    (price uint)
    (quantity uint)
    (in-stock bool)
  )
  (let (
    (price-key { drug-id: drug-id, pharmacy-id: pharmacy-id })
  )
    (asserts! (is-some (map-get? drugs drug-id)) ERR-DRUG-NOT-FOUND)
    (asserts! (is-some (map-get? pharmacies pharmacy-id)) ERR-PHARMACY-NOT-FOUND)
    (asserts! (>= price MIN-DRUG-PRICE) ERR-INVALID-PRICE)
    (asserts! (> quantity u0) ERR-INVALID-PRICE)
    
    (map-set drug-prices price-key
      {
        price: price,
        quantity: quantity,
        last-updated: stacks-block-height,
        in-stock: in-stock,
        verified: false
      }
    )
    
    (ok true)
  )
)

;; Add insurance plan information
(define-public (add-insurance-plan
    (plan-name (string-utf8 100))
    (provider (string-utf8 100))
    (copay-generic uint)
    (copay-brand uint)
    (deductible uint)
    (coverage-percentage uint)
    (formulary-tier (string-ascii 10))
  )
  (let (
    (insurance-id (var-get next-insurance-id))
  )
    (asserts! (var-get platform-active) ERR-NOT-AUTHORIZED)
    (asserts! (<= coverage-percentage u10000) ERR-INVALID-PRICE)
    
    (map-set insurance-plans insurance-id
      {
        plan-name: plan-name,
        provider: provider,
        copay-generic: copay-generic,
        copay-brand: copay-brand,
        deductible: deductible,
        coverage-percentage: coverage-percentage,
        formulary-tier: formulary-tier,
        active: true
      }
    )
    
    (var-set next-insurance-id (+ insurance-id u1))
    (ok insurance-id)
  )
)

;; Map generic alternatives to brand drugs
(define-public (add-generic-alternative
    (brand-drug-id uint)
    (generic-drug-id uint)
    (bioequivalence bool)
    (average-savings uint)
  )
  (begin
    (asserts! (is-some (map-get? drugs brand-drug-id)) ERR-DRUG-NOT-FOUND)
    (asserts! (is-some (map-get? drugs generic-drug-id)) ERR-DRUG-NOT-FOUND)
    (asserts! (<= average-savings MAX-SAVINGS-PERCENTAGE) ERR-INVALID-PRICE)
    
    (map-set generic-alternatives brand-drug-id
      {
        generic-drug-id: generic-drug-id,
        bioequivalence: bioequivalence,
        average-savings: average-savings,
        fda-approved: true
      }
    )
    
    (ok true)
  )
)

;; Save user medication for price tracking
(define-public (save-user-medication
    (drug-id uint)
    (dosage (string-utf8 50))
    (quantity-monthly uint)
    (preferred-pharmacy uint)
    (insurance-id (optional uint))
    (price-alert-threshold uint)
  )
  (let (
    (user-med-key { user: tx-sender, drug-id: drug-id })
  )
    (asserts! (is-some (map-get? drugs drug-id)) ERR-DRUG-NOT-FOUND)
    (asserts! (is-some (map-get? pharmacies preferred-pharmacy)) ERR-PHARMACY-NOT-FOUND)
    
    (map-set user-medications user-med-key
      {
        dosage: dosage,
        quantity-monthly: quantity-monthly,
        preferred-pharmacy: preferred-pharmacy,
        insurance-id: insurance-id,
        price-alert-threshold: price-alert-threshold
      }
    )
    
    (ok true)
  )
)

;; Read-only functions

(define-read-only (get-drug-info (drug-id uint))
  (map-get? drugs drug-id)
)

(define-read-only (get-pharmacy-info (pharmacy-id uint))
  (map-get? pharmacies pharmacy-id)
)

(define-read-only (get-drug-price (drug-id uint) (pharmacy-id uint))
  (map-get? drug-prices { drug-id: drug-id, pharmacy-id: pharmacy-id })
)

(define-read-only (get-insurance-plan (insurance-id uint))
  (map-get? insurance-plans insurance-id)
)

(define-read-only (get-generic-alternative (brand-drug-id uint))
  (map-get? generic-alternatives brand-drug-id)
)

(define-read-only (get-user-medication (user principal) (drug-id uint))
  (map-get? user-medications { user: user, drug-id: drug-id })
)

(define-read-only (calculate-best-price
    (drug-id uint)
    (insurance-id (optional uint))
    (is-generic bool)
  )
  (let (
    (base-price u5000000) ;; Default high price for comparison
  )
    (match insurance-id
      insurance
        (calculate-insurance-cost base-price insurance is-generic)
      base-price
    )
  )
)

(define-read-only (get-platform-stats)
  {
    total-drugs: (var-get next-drug-id),
    total-pharmacies: (var-get next-pharmacy-id),
    total-insurance-plans: (var-get next-insurance-id),
    platform-active: (var-get platform-active)
  }
)

