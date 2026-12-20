-- Extensión de PostgreSQL para evitar citas traslapadas en el mismo horario
CREATE EXTENSION IF NOT EXISTS btree_gist;

-- ============================================================
-- 1. IDENTIDAD Y ACCESO (TABLA PADRE)
-- ============================================================
CREATE TABLE usuarios (
    id_usuario  BIGSERIAL PRIMARY KEY,
    nombre      VARCHAR(50)  NOT NULL,
    apellido    VARCHAR(50)  NOT NULL,
    correo      VARCHAR(100) NOT NULL UNIQUE,
    password    VARCHAR(255) NOT NULL, -- 255 para soportar hash BCrypt sin truncar
    rol         VARCHAR(20)  NOT NULL,
    activo      BOOLEAN      NOT NULL DEFAULT TRUE,
    creado_en   TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    CONSTRAINT chk_usuario_rol CHECK (rol IN ('ADMIN', 'RECEPTIONIST', 'DOCTOR', 'PATIENT'))
);

-- ============================================================
-- 2. PERFILES ESPECIALIZADOS (SHARED PK: id_usuario es PK y FK)
-- ============================================================
CREATE TABLE doctores (
    id_usuario    BIGINT      PRIMARY KEY REFERENCES usuarios(id_usuario) ON DELETE CASCADE,
    cedula        VARCHAR(20) NOT NULL UNIQUE,
    especialidad  VARCHAR(50) NOT NULL,
    consultorio   VARCHAR(20) NOT NULL
);

CREATE TABLE pacientes (
    id_usuario       BIGINT      PRIMARY KEY REFERENCES usuarios(id_usuario) ON DELETE CASCADE,
    curp             VARCHAR(18) NOT NULL UNIQUE,
    fecha_nacimiento DATE        NOT NULL,
    tipo_sangre      VARCHAR(4),
    telefono         VARCHAR(15) NOT NULL,
    CONSTRAINT chk_fecha_nacimiento CHECK (fecha_nacimiento < CURRENT_DATE),
    CONSTRAINT chk_tipo_sangre CHECK (tipo_sangre IN ('A+','A-','B+','B-','AB+','AB-','O+','O-'))
);

-- ============================================================
-- 3. CITAS (1:N con doctores y 1:N con pacientes)
-- ============================================================
CREATE TABLE citas (
    id_cita       BIGSERIAL    PRIMARY KEY,
    id_paciente   BIGINT       NOT NULL REFERENCES pacientes(id_usuario),
    id_doctor     BIGINT       NOT NULL REFERENCES doctores(id_usuario),
    creada_por_id BIGINT       REFERENCES usuarios(id_usuario), -- Opcional: recepcionista o usuario que agendó
    tipo          VARCHAR(50)  NOT NULL,
    fecha_inicio  TIMESTAMPTZ  NOT NULL,
    fecha_fin     TIMESTAMPTZ  NOT NULL,
    estado        VARCHAR(20)  NOT NULL DEFAULT 'PROGRAMADA',
    motivo        VARCHAR(300),
    creado_en     TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    actualizado_en TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT chk_cita_fechas CHECK (fecha_fin > fecha_inicio),
    CONSTRAINT chk_cita_estado CHECK (estado IN ('PROGRAMADA', 'COMPLETADA', 'CANCELADA', 'NO_ASISTIO')),
    -- Impide que un doctor tenga dos citas activas traslapadas
    CONSTRAINT ex_doctor_sin_traslape EXCLUDE USING gist (
        id_doctor WITH =,
        tstzrange(fecha_inicio, fecha_fin) WITH &&
    ) WHERE (estado <> 'CANCELADA')
);

CREATE INDEX idx_citas_doctor_fecha ON citas (id_doctor, fecha_inicio);
CREATE INDEX idx_citas_paciente     ON citas (id_paciente);

-- ============================================================
-- 4. EXPEDIENTE CLÍNICO (1:1 con citas)
-- ============================================================
CREATE TABLE expedientes_clinicos (
    id_expediente  BIGSERIAL   PRIMARY KEY,
    id_cita        BIGINT      NOT NULL UNIQUE REFERENCES citas(id_cita),
    diagnostico    TEXT        NOT NULL,
    tratamiento    TEXT        NOT NULL,
    notas          TEXT,
    creado_en      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    actualizado_en TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- ============================================================
-- 5. AUDITORÍA AUTOMÁTICA (TRIGGER CON JSONB)
-- ============================================================
CREATE TABLE auditoria (
    id_auditoria     BIGSERIAL    PRIMARY KEY,
    tabla            VARCHAR(60)  NOT NULL,
    registro_id      BIGINT       NOT NULL,
    accion           VARCHAR(10)  NOT NULL,
    datos_anteriores JSONB,
    datos_nuevos     JSONB,
    modificado_por   VARCHAR(100) NOT NULL DEFAULT CURRENT_USER,
    modificado_en    TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    CONSTRAINT chk_auditoria_accion CHECK (accion IN ('INSERT', 'UPDATE', 'DELETE'))
);

CREATE OR REPLACE FUNCTION fn_registrar_auditoria()
RETURNS TRIGGER AS $$
BEGIN
    IF (TG_OP = 'INSERT') THEN
        INSERT INTO auditoria (tabla, registro_id, accion, datos_nuevos)
        VALUES (
            TG_TABLE_NAME,
            CASE TG_TABLE_NAME
                WHEN 'citas' THEN NEW.id_cita
                WHEN 'expedientes_clinicos' THEN NEW.id_expediente
            END,
            'INSERT',
            to_jsonb(NEW)
        );
        RETURN NEW;
    ELSIF (TG_OP = 'UPDATE') THEN
        INSERT INTO auditoria (tabla, registro_id, accion, datos_anteriores, datos_nuevos)
        VALUES (
            TG_TABLE_NAME,
            CASE TG_TABLE_NAME
                WHEN 'citas' THEN NEW.id_cita
                WHEN 'expedientes_clinicos' THEN NEW.id_expediente
            END,
            'UPDATE',
            to_jsonb(OLD),
            to_jsonb(NEW)
        );
        RETURN NEW;
    ELSIF (TG_OP = 'DELETE') THEN
        INSERT INTO auditoria (tabla, registro_id, accion, datos_anteriores)
        VALUES (
            TG_TABLE_NAME,
            CASE TG_TABLE_NAME
                WHEN 'citas' THEN OLD.id_cita
                WHEN 'expedientes_clinicos' THEN OLD.id_expediente
            END,
            'DELETE',
            to_jsonb(OLD)
        );
        RETURN OLD;
    END IF;
    RETURN NULL;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_auditoria_citas
AFTER INSERT OR UPDATE OR DELETE ON citas
FOR EACH ROW EXECUTE FUNCTION fn_registrar_auditoria();

CREATE TRIGGER trg_auditoria_expedientes
AFTER INSERT OR UPDATE OR DELETE ON expedientes_clinicos
FOR EACH ROW EXECUTE FUNCTION fn_registrar_auditoria();