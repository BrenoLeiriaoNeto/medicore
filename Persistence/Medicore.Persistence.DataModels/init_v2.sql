-- ============================================================================
-- MEDICORE ERP v2 - POSTGRESQL SCHEMA BLUEPRINT
-- Architecture: Clean Architecture + Hybrid CQRS (EF Core Write / Dapper Read)
-- Principles: Structural Armor Only (Business Rules live in C# Domain/App)
--             + Optional Tenant Isolation via PostgreSQL RLS
-- ============================================================================

-- Note: gen_random_uuid() is built-in since PostgreSQL 13 (no pgcrypto needed).

-- ============================================================================
-- 1. TENANTS (CLINICS)
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.clinics (
                                              id                UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    legal_name        VARCHAR(200) NOT NULL,
    trade_name        VARCHAR(200) NOT NULL,
    tax_id            VARCHAR(18)  NOT NULL, -- CNPJ (formatted or digits)
    email             VARCHAR(256),
    phone             VARCHAR(30),
    timezone          VARCHAR(64)  NOT NULL DEFAULT 'America/Sao_Paulo',
    pdf_storage_mode  VARCHAR(16)  NOT NULL DEFAULT 'BOTH',
    is_active         BOOLEAN      NOT NULL DEFAULT TRUE,
    created_at        TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at        TIMESTAMPTZ  NOT NULL DEFAULT NOW(),

    CONSTRAINT uq_clinics_tax_id UNIQUE (tax_id),
    CONSTRAINT chk_clinics_pdf_storage_mode CHECK (
                                                      pdf_storage_mode IN ('LOCAL', 'CLOUD', 'BOTH')
    )
    );

-- ============================================================================
-- 2. USERS & FIRST-PARTY AUTH (ASP.NET CORE IDENTITY COMPATIBLE + REFRESH TOKENS)
-- ============================================================================
-- Aligned with IdentityUser<Guid> mapped via EFCore.NamingConventions to `users`.
-- Role claims/assignments can live in `user_role` (fast single-role ERP model)
-- and/or ASP.NET Identity role tables if multi-role is needed later.

CREATE TABLE IF NOT EXISTS public.users (
                                            id                       UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    clinic_id                UUID         NOT NULL REFERENCES public.clinics(id),

    -- Domain profile fields
    full_name                VARCHAR(200) NOT NULL,
    role                     VARCHAR(32)  NOT NULL DEFAULT 'PATIENT',
    document                 VARCHAR(32),          -- CPF (patient), CRM (doctor), or staff ID
    specialty                VARCHAR(120),         -- Filled when role = 'DOCTOR'
    birth_date               DATE,
    is_active                BOOLEAN      NOT NULL DEFAULT TRUE,

    -- ASP.NET Core Identity core fields
    user_name                VARCHAR(256) NOT NULL,
    normalized_user_name     VARCHAR(256) NOT NULL,
    email                    VARCHAR(256) NOT NULL,
    normalized_email         VARCHAR(256) NOT NULL,
    email_confirmed          BOOLEAN      NOT NULL DEFAULT FALSE,
    password_hash            TEXT,
    security_stamp           TEXT,
    concurrency_stamp        TEXT,
    phone_number             VARCHAR(30),
    phone_number_confirmed   BOOLEAN      NOT NULL DEFAULT FALSE,
    two_factor_enabled       BOOLEAN      NOT NULL DEFAULT FALSE,
    lockout_end              TIMESTAMPTZ,
    lockout_enabled          BOOLEAN      NOT NULL DEFAULT TRUE,
    access_failed_count      INTEGER      NOT NULL DEFAULT 0,

    created_at               TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at               TIMESTAMPTZ  NOT NULL DEFAULT NOW(),

    CONSTRAINT uq_users_clinic_normalized_email UNIQUE (clinic_id, normalized_email),
    CONSTRAINT uq_users_clinic_normalized_username UNIQUE (clinic_id, normalized_user_name),
    CONSTRAINT chk_users_role CHECK (
                                        role IN ('ADMIN', 'PATIENT', 'RECEPTIONIST', 'INVENTORY_MANAGER', 'DOCTOR')
    ),
    CONSTRAINT chk_users_birth_date CHECK (
                                              birth_date IS NULL OR birth_date >= DATE '1900-01-01'
                                          ),
    CONSTRAINT chk_users_access_failed_count CHECK (access_failed_count >= 0)
    );

CREATE INDEX IF NOT EXISTS idx_users_clinic_role_active
    ON public.users (clinic_id, role)
    WHERE is_active = TRUE;

CREATE UNIQUE INDEX IF NOT EXISTS uq_users_clinic_document
    ON public.users (clinic_id, document)
    WHERE document IS NOT NULL;

-- Rotating Refresh Tokens (stored as SHA-256 hash; supports reuse detection & remote logout)
CREATE TABLE IF NOT EXISTS public.refresh_tokens (
                                                     id                      UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    clinic_id               UUID         NOT NULL REFERENCES public.clinics(id),
    user_id                 UUID         NOT NULL REFERENCES public.users(id) ON DELETE CASCADE,
    token_hash              VARCHAR(128) NOT NULL,
    family_id               UUID         NOT NULL,
    device_info             VARCHAR(256),
    ip_address              VARCHAR(64),
    expires_at              TIMESTAMPTZ  NOT NULL,
    revoked_at              TIMESTAMPTZ,
    revocation_reason       VARCHAR(200),
    replaced_by_token_hash  VARCHAR(128),
    created_at              TIMESTAMPTZ  NOT NULL DEFAULT NOW(),

    CONSTRAINT uq_refresh_tokens_hash UNIQUE (token_hash),
    CONSTRAINT chk_refresh_tokens_dates CHECK (expires_at > created_at)
    );

CREATE INDEX IF NOT EXISTS idx_refresh_tokens_user_active
    ON public.refresh_tokens (clinic_id, user_id, expires_at DESC)
    WHERE revoked_at IS NULL;

CREATE INDEX IF NOT EXISTS idx_refresh_tokens_family
    ON public.refresh_tokens (clinic_id, family_id);

-- ============================================================================
-- 3. INVENTORY & MEDICATIONS
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.medications (
                                                  id                UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    clinic_id         UUID         NOT NULL REFERENCES public.clinics(id),
    sku               VARCHAR(50)  NOT NULL,
    name              VARCHAR(200) NOT NULL,
    active_ingredient VARCHAR(200) NOT NULL,
    unit_of_measure   VARCHAR(60)  NOT NULL DEFAULT 'Box',
    current_quantity  INTEGER      NOT NULL DEFAULT 0,
    minimum_stock     INTEGER      NOT NULL DEFAULT 50,
    status            VARCHAR(20)  NOT NULL DEFAULT 'NORMAL',
    is_active         BOOLEAN      NOT NULL DEFAULT TRUE, -- Soft delete preserves audit history
    created_at        TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at        TIMESTAMPTZ  NOT NULL DEFAULT NOW(),

    CONSTRAINT uq_medications_clinic_sku UNIQUE (clinic_id, sku),
    CONSTRAINT chk_medications_current_quantity CHECK (current_quantity >= 0),
    CONSTRAINT chk_medications_minimum_stock CHECK (minimum_stock >= 0),
    CONSTRAINT chk_medications_status CHECK (status IN ('NORMAL', 'LOW_STOCK'))
    );

CREATE INDEX IF NOT EXISTS idx_medications_clinic_active_status
    ON public.medications (clinic_id, status)
    WHERE is_active = TRUE;

-- Stock Purchase / Restock Orders
CREATE TABLE IF NOT EXISTS public.stock_orders (
                                                   id                     UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    clinic_id              UUID          NOT NULL REFERENCES public.clinics(id),
    medication_id          UUID          NOT NULL REFERENCES public.medications(id),
    requested_quantity     INTEGER       NOT NULL,
    unit_cost              NUMERIC(12,2), -- Optional until Financial Module (Accounts Payable)
    status                 VARCHAR(20)   NOT NULL DEFAULT 'PENDING',
    requesting_doctor_id   UUID          REFERENCES public.users(id),
    responsible_manager_id UUID          REFERENCES public.users(id),
    justification          TEXT,
    created_at             TIMESTAMPTZ   NOT NULL DEFAULT NOW(),
    updated_at             TIMESTAMPTZ   NOT NULL DEFAULT NOW(),

    CONSTRAINT chk_stock_orders_quantity CHECK (requested_quantity > 0),
    CONSTRAINT chk_stock_orders_unit_cost CHECK (unit_cost IS NULL OR unit_cost >= 0),
    CONSTRAINT chk_stock_orders_status CHECK (
                                                 status IN ('PENDING', 'APPROVED', 'RECEIVED', 'CANCELLED')
    )
    );

CREATE INDEX IF NOT EXISTS idx_stock_orders_clinic_status
    ON public.stock_orders (clinic_id, status, created_at DESC);

-- Immutable Stock Movement Audit Trail (append-only enforced in Application)
CREATE TABLE IF NOT EXISTS public.stock_movements (
                                                      id                     UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    clinic_id              UUID        NOT NULL REFERENCES public.clinics(id),
    medication_id          UUID        NOT NULL REFERENCES public.medications(id),
    movement_type          VARCHAR(20) NOT NULL,
    previous_quantity      INTEGER     NOT NULL,
    moved_quantity         INTEGER     NOT NULL,
    resulting_quantity     INTEGER     NOT NULL,
    responsible_manager_id UUID        NOT NULL REFERENCES public.users(id),
    requesting_doctor_id   UUID        REFERENCES public.users(id),
    notes                  TEXT,
    created_at             TIMESTAMPTZ NOT NULL DEFAULT NOW(),

    CONSTRAINT chk_stock_movements_type CHECK (
                                                  movement_type IN ('INBOUND', 'OUTBOUND', 'ADJUSTMENT')
    ),
    CONSTRAINT chk_stock_movements_quantities CHECK (
                                                        previous_quantity >= 0
                                                        AND moved_quantity >= 0
                                                        AND resulting_quantity >= 0
                                                    )
    );

CREATE INDEX IF NOT EXISTS idx_stock_movements_clinic_created
    ON public.stock_movements (clinic_id, created_at DESC);

CREATE INDEX IF NOT EXISTS idx_stock_movements_clinic_medication
    ON public.stock_movements (clinic_id, medication_id, created_at DESC);

-- ============================================================================
-- 4. SCHEDULING & CLINICAL WORKFLOW
-- ============================================================================

-- Appointments (Double-booking prevented atomically by partial unique index)
CREATE TABLE IF NOT EXISTS public.appointments (
                                                   id                     UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    clinic_id              UUID        NOT NULL REFERENCES public.clinics(id),
    patient_id             UUID        NOT NULL REFERENCES public.users(id),
    doctor_id              UUID        NOT NULL REFERENCES public.users(id),
    starts_at              TIMESTAMPTZ NOT NULL,
    ends_at                TIMESTAMPTZ NOT NULL,
    status                 VARCHAR(32) NOT NULL DEFAULT 'SCHEDULED',
    triage_level           VARCHAR(24),
    triage_notes           TEXT,
    change_reason          TEXT,
    patient_suggested_time TIMESTAMPTZ,
    charge_cancellation_fee BOOLEAN    NOT NULL DEFAULT FALSE,
    notes                  TEXT,
    updated_by_id          UUID        REFERENCES public.users(id),
    created_at             TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at             TIMESTAMPTZ NOT NULL DEFAULT NOW(),

    CONSTRAINT chk_appointments_time_range CHECK (ends_at > starts_at),
    CONSTRAINT chk_appointments_status CHECK (
                                                 status IN (
                                                 'SCHEDULED',
                                                 'CONFIRMED',
                                                 'IN_PROGRESS',
                                                 'COMPLETED',
                                                 'CANCELLED',
                                                 'NO_SHOW_CHARGED',
                                                 'RESCHEDULE_REQUESTED'
                                                           )
    ),
    CONSTRAINT chk_appointments_triage_level CHECK (
                                                       triage_level IS NULL OR triage_level IN (
                                                       'EMERGENCY',
                                                       'VERY_URGENT',
                                                       'URGENT',
                                                       'LESS_URGENT',
                                                       'NON_URGENT'
                                                                                               )
    )
    );

-- Critical concurrency guard: blocks doctor double-booking under parallel requests
CREATE UNIQUE INDEX IF NOT EXISTS uq_appointments_clinic_doctor_active_slot
    ON public.appointments (clinic_id, doctor_id, starts_at)
    WHERE status NOT IN ('CANCELLED', 'NO_SHOW_CHARGED');

CREATE INDEX IF NOT EXISTS idx_appointments_clinic_starts_at
    ON public.appointments (clinic_id, starts_at);

CREATE INDEX IF NOT EXISTS idx_appointments_clinic_patient
    ON public.appointments (clinic_id, patient_id, starts_at DESC);

-- Clinical Consultations (1:1 with Appointment)
CREATE TABLE IF NOT EXISTS public.consultations (
                                                    id                        UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    clinic_id                 UUID        NOT NULL REFERENCES public.clinics(id),
    appointment_id            UUID        NOT NULL REFERENCES public.appointments(id) ON DELETE CASCADE,
    patient_id                UUID        NOT NULL REFERENCES public.users(id),
    doctor_id                 UUID        NOT NULL REFERENCES public.users(id),
    chief_complaint_evolution TEXT,
    diagnosis                 TEXT,
    icd_code                  VARCHAR(16),
    treatment_plan            TEXT,
    started_at                TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    finalized_at              TIMESTAMPTZ,
    created_at                TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at                TIMESTAMPTZ NOT NULL DEFAULT NOW(),

    CONSTRAINT uq_consultations_appointment_id UNIQUE (appointment_id),
    CONSTRAINT chk_consultations_finalized_after_start CHECK (
                                                                 finalized_at IS NULL OR finalized_at >= started_at
                                                             )
    );

CREATE INDEX IF NOT EXISTS idx_consultations_clinic_patient_finalized
    ON public.consultations (clinic_id, patient_id, finalized_at DESC);

-- Append-only Clinical Addenda (allows erratas/notes after consultation lock without mutating history)
CREATE TABLE IF NOT EXISTS public.consultation_addenda (
                                                           id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    clinic_id       UUID        NOT NULL REFERENCES public.clinics(id),
    consultation_id UUID        NOT NULL REFERENCES public.consultations(id) ON DELETE CASCADE,
    doctor_id       UUID        NOT NULL REFERENCES public.users(id),
    content         TEXT        NOT NULL,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),

    CONSTRAINT chk_consultation_addenda_content CHECK (char_length(btrim(content)) >= 5)
    );

CREATE INDEX IF NOT EXISTS idx_consultation_addenda_consultation
    ON public.consultation_addenda (clinic_id, consultation_id, created_at ASC);

-- Prescriptions (1:1 with Consultation, with validity and retroactive reissue workflow)
CREATE TABLE IF NOT EXISTS public.prescriptions (
                                                    id                        UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    clinic_id                 UUID        NOT NULL REFERENCES public.clinics(id),
    consultation_id           UUID        NOT NULL REFERENCES public.consultations(id) ON DELETE CASCADE,
    patient_id                UUID        NOT NULL REFERENCES public.users(id),
    doctor_id                 UUID        NOT NULL REFERENCES public.users(id),
    issued_at                 TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    valid_until               TIMESTAMPTZ NOT NULL,
    status                    VARCHAR(24) NOT NULL DEFAULT 'ACTIVE',
    general_notes             TEXT,
    patient_reissue_reason    TEXT,
    doctor_justification      TEXT,
    retroactively_released_at TIMESTAMPTZ,
    created_at                TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at                TIMESTAMPTZ NOT NULL DEFAULT NOW(),

    CONSTRAINT uq_prescriptions_consultation_id UNIQUE (consultation_id),
    CONSTRAINT chk_prescriptions_validity CHECK (valid_until > issued_at),
    CONSTRAINT chk_prescriptions_status CHECK (
                                                  status IN ('ACTIVE', 'EXPIRED', 'REISSUE_REQUESTED', 'REISSUED', 'REJECTED')
    )
    );

CREATE INDEX IF NOT EXISTS idx_prescriptions_clinic_patient_status
    ON public.prescriptions (clinic_id, patient_id, status, issued_at DESC);

CREATE INDEX IF NOT EXISTS idx_prescriptions_clinic_doctor_pending
    ON public.prescriptions (clinic_id, doctor_id, issued_at DESC)
    WHERE status = 'REISSUE_REQUESTED';

-- Prescription Items (supports both catalog medications and external pharmacy free-text)
CREATE TABLE IF NOT EXISTS public.prescription_items (
                                                         id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    clinic_id       UUID         NOT NULL REFERENCES public.clinics(id),
    prescription_id UUID         NOT NULL REFERENCES public.prescriptions(id) ON DELETE CASCADE,
    medication_id   UUID         REFERENCES public.medications(id),
    medication_name VARCHAR(200) NOT NULL,
    dosage          VARCHAR(120) NOT NULL,
    frequency       VARCHAR(120) NOT NULL,
    duration_days   INTEGER      NOT NULL,
    instructions    TEXT,

    CONSTRAINT chk_prescription_items_duration CHECK (duration_days > 0 AND duration_days <= 365)
    );

CREATE INDEX IF NOT EXISTS idx_prescription_items_prescription
    ON public.prescription_items (clinic_id, prescription_id);

-- Living Clinical Anamnesis (1 updatable record per patient per clinic)
CREATE TABLE IF NOT EXISTS public.anamneses (
                                                id                     UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    clinic_id              UUID        NOT NULL REFERENCES public.clinics(id),
    patient_id             UUID        NOT NULL REFERENCES public.users(id) ON DELETE CASCADE,
    blood_type             VARCHAR(4),
    allergies              TEXT,
    chronic_conditions     TEXT,
    continuous_medications TEXT,
    previous_surgeries     TEXT,
    family_history         TEXT,
    general_notes          TEXT,
    updated_by_id          UUID        REFERENCES public.users(id),
    created_at             TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at             TIMESTAMPTZ NOT NULL DEFAULT NOW(),

    CONSTRAINT uq_anamneses_clinic_patient UNIQUE (clinic_id, patient_id),
    CONSTRAINT chk_anamneses_blood_type CHECK (
                                                  blood_type IS NULL OR blood_type IN ('A+', 'A-', 'B+', 'B-', 'AB+', 'AB-', 'O+', 'O-')
    )
    );

-- ============================================================================
-- 5. OPTIONAL MULTI-TENANCY SAFETY NET (POSTGRESQL ROW LEVEL SECURITY)
-- ============================================================================
-- How this works with ASP.NET Core (EF Core + Dapper):
--   1. Migrations run with the table owner / `postgres` role (bypasses RLS).
--   2. Runtime API connects with a dedicated non-superuser role (`medicore_app`),
--      which IS strictly restricted by the policies below.
--   3. At the start of each DB transaction/command, an EF Core DbConnectionInterceptor
--      (and Dapper ConnectionFactory) executes:
--         SELECT set_config('app.current_clinic_id', @clinicId, true);
--      The 3rd argument (`true`) scopes the variable strictly to the current
--      transaction, making it 100% safe with Npgsql Connection Pooling.
--   4. If `app.current_clinic_id` is NOT set, `current_clinic_id()` returns NULL
--      and queries return 0 rows (fail-closed by default!).
-- ============================================================================

CREATE OR REPLACE FUNCTION public.current_clinic_id()
RETURNS UUID
LANGUAGE sql
STABLE
AS $$
SELECT NULLIF(current_setting('app.current_clinic_id', true), '')::UUID;
$$;

-- Dedicated runtime role for the ASP.NET Core API (change password in production)
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'medicore_app') THEN
CREATE ROLE medicore_app LOGIN PASSWORD 'ChangeMeInDev!2026' NOSUPERUSER NOCREATEDB NOCREATEROLE;
END IF;
END $$;

GRANT USAGE ON SCHEMA public TO medicore_app;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO medicore_app;
GRANT EXECUTE ON FUNCTION public.current_clinic_id() TO medicore_app;
ALTER DEFAULT PRIVILEGES IN SCHEMA public
  GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO medicore_app;

-- Enable RLS on all tenant-scoped tables
DO $$
DECLARE
v_table TEXT;
  v_tables TEXT[] := ARRAY[
    'users',
    'refresh_tokens',
    'medications',
    'stock_orders',
    'stock_movements',
    'appointments',
    'consultations',
    'consultation_addenda',
    'prescriptions',
    'prescription_items',
    'anamneses'
  ];
BEGIN
  FOREACH v_table IN ARRAY v_tables LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY;', v_table);
EXECUTE format('DROP POLICY IF EXISTS tenant_isolation ON public.%I;', v_table);
EXECUTE format(
        'CREATE POLICY tenant_isolation ON public.%I
           FOR ALL TO medicore_app
           USING (clinic_id = public.current_clinic_id())
           WITH CHECK (clinic_id = public.current_clinic_id());',
        v_table
        );
END LOOP;
END $$;