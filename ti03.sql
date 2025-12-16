-- Rodar como usuário com permissões CREATE, INSERT, UPDATE, DELETE, ALTER, EXECUTE

DROP DATABASE IF EXISTS salão_essencia_feminina;
CREATE DATABASE salão_essencia_feminina CHARACTER SET utf8mb4 COLLATE utf8mb4_general_ci;
USE salão_essencia_feminina;

-- Tabela Clientes (somente público feminino)
CREATE TABLE clientes (
  Id_cliente INT AUTO_INCREMENT PRIMARY KEY,
  Nome_completo VARCHAR(200) NOT NULL,
  Data_nascimento DATE NOT NULL,
  Telefone VARCHAR(50),
  Email VARCHAR(150),
  Observacoes TEXT,
  Sexo ENUM(‘F’) NOT NULL DEFAULT ‘F’,
  Created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  Updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  CONSTRAINT chk_cliente_feminino CHECK (sexo = ‘F’)
);

-- Tabela Profissionais
CREATE TABLE profissionais (
  Id_profissional INT AUTO_INCREMENT PRIMARY KEY,
  Nome VARCHAR(150) NOT NULL,
  Especialidade VARCHAR(100),
  Ativo BOOLEAN NOT NULL DEFAULT TRUE,
  Created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
);

-- Tabela Servicos (catálogo)
CREATE TABLE servicos (
  Id_servico INT AUTO_INCREMENT PRIMARY KEY,
  Nome_servico VARCHAR(150) NOT NULL,
  Preco_base DECIMAL(10,2) NOT NULL DEFAULT 0.00,
  Tempo_estimado_min INT NOT NULL, -- minutos
  Descricao TEXT,
  Created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
);

-- Tabela Agendamentos
CREATE TABLE agendamentos (
  Id_agendamento INT AUTO_INCREMENT PRIMARY KEY,
  Id_cliente INT NOT NULL,
  Id_profissional INT NOT NULL,
  Data_hora_inicio DATETIME NOT NULL,
  Data_hora_fim DATETIME NOT NULL,
  Status ENUM(‘Agendado’,’Confirmado’,’Concluído’,’Cancelado’,’No-Show’) NOT NULL DEFAULT ‘Agendado’,
  Observacoes TEXT,
  Created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  Updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  CONSTRAINT fk_agendamento_cliente FOREIGN KEY (id_cliente) REFERENCES clientes(id_cliente),
  CONSTRAINT fk_agendamento_profissional FOREIGN KEY (id_profissional) REFERENCES profissionais(id_profissional)
);

-- Tabela Associativa: Agendamento_Detalhes (itens do agendamento)
CREATE TABLE agendamento_detalhes (
  Id_detalhe INT AUTO_INCREMENT PRIMARY KEY,
  Id_agendamento INT NOT NULL,
  Id_servico INT NOT NULL,
  Preco_praticado DECIMAL(10,2) NOT NULL,
  Created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  CONSTRAINT fk_det_agendamento FOREIGN KEY (id_agendamento) REFERENCES agendamentos(id_agendamento) ON DELETE CASCADE,
  CONSTRAINT fk_det_servico FOREIGN KEY (id_servico) REFERENCES servicos(id_servico)
);

-- Índices para performance de checagem de conflitos
CREATE INDEX idx_agendamento_prof_horario ON agendamentos (id_profissional, data_hora_inicio, data_hora_fim, status);

-- PROCEDURE: cria_agendamento_com_itens
-- Parâmetros:
--   p_id_cliente      INT
--   p_id_profissional INT
--   p_start           DATETIME
--   p_items           JSON  -> formato: [ {“id_servico”:1, “preco_praticado”:50.00}, {“id_servico”:2} ]
--                  Se preco_praticado ausente, será usado preco_base do servico.
-- Comportamento:
--   - soma tempo_estimado_min dos servicos passados
--   - calcula data_hora_fim = p_start + SUM(minutos)
--   - verifica conflitos com agendamentos existentes para o mesmo profissional (status Agendado/Confirmado)
--   - se OK, cria agendamento e insere detalhes

DROP PROCEDURE IF EXISTS cria_agendamento_com_itens;
DELIMITER $$
CREATE PROCEDURE cria_agendamento_com_itens(
  IN p_id_cliente INT,
  IN p_id_profissional INT,
  IN p_start DATETIME,
  IN p_items JSON
)
BEGIN
  DECLARE v_total_min INT DEFAULT 0;
  DECLARE v_end DATETIME;
  DECLARE v_conflicts INT DEFAULT 0;
  DECLARE v_new_agendamento_id INT;

  -- Checa cliente existe e é feminino
  IF (SELECT COUNT(*) FROM clientes WHERE id_cliente = p_id_cliente) = 0 THEN
    SIGNAL SQLSTATE ‘45000’ SET MESSAGE_TEXT = ‘Cliente não encontrado.’;
  END IF;

  -- Checa profissional existe e ativo
  IF (SELECT COUNT(*) FROM profissionais WHERE id_profissional = p_id_profissional AND ativo = TRUE) = 0 THEN
    SIGNAL SQLSTATE ‘45000’ SET MESSAGE_TEXT = ‘Profissional não encontrado ou inativo.’;
  END IF;

  -- Extrai ids e soma tempo_estimado_min usando JSON_TABLE
  SELECT COALESCE(SUM(s.tempo_estimado_min),0) INTO v_total_min
  FROM (
    SELECT jt.id_servico
    FROM JSON_TABLE(p_items, ‘$[*]’ COLUMNS (
      Id_servico INT PATH ‘$.id_servico’
    )) AS jt
  ) AS list
  JOIN servicos s ON s.id_servico = list.id_servico;

  IF v_total_min <= 0 THEN
    SIGNAL SQLSTATE ‘45000’ SET MESSAGE_TEXT = ‘Nenhum serviço válido fornecido (tempo total = 0).’;
  END IF;

  SET v_end = p_start + INTERVAL v_total_min MINUTE;

  -- Verifica conflitos: existe agendamento para o mesmo profissional
  -- com status que bloqueia (Agendado, Confirmado) e que intercepte o intervalo [p_start, v_end)
  SELECT COUNT(*) INTO v_conflicts
  FROM agendamentos a
  WHERE a.id_profissional = p_id_profissional
    AND a.status IN (‘Agendado’,’Confirmado’)
    AND NOT (v_end <= a.data_hora_inicio OR p_start >= a.data_hora_fim);

  IF v_conflicts > 0 THEN
    SIGNAL SQLSTATE ‘45000’ SET MESSAGE_TEXT = ‘Conflito de horário: profissional já tem agendamento nesse período.’;
  END IF;

  -- Tudo ok: insere agendamento
  INSERT INTO agendamentos (id_cliente, id_profissional, data_hora_inicio, data_hora_fim, status)
  VALUES (p_id_cliente, p_id_profissional, p_start, v_end, ‘Agendado’);

  SET v_new_agendamento_id = LAST_INSERT_ID();

  -- Insere detalhes: para cada entrada JSON, usa preco_praticado se fornecido, senão preco_base
  INSERT INTO agendamento_detalhes (id_agendamento, id_servico, preco_praticado)
  SELECT
    V_new_agendamento_id,
    Jt.id_servico,
    COALESCE(jt.preco_praticado, s.preco_base)
  FROM JSON_TABLE(p_items, ‘$[*]’ COLUMNS (
    Id_servico INT PATH ‘$.id_servico’,
    Preco_praticado DECIMAL(10,2) PATH ‘$.preco_praticado’ ERROR ON ERROR NULL ON EMPTY
  )) AS jt
  JOIN servicos s ON s.id_servico = jt.id_servico;

  -- Retorna id criado (via SELECT)
  SELECT v_new_agendamento_id AS id_agendamento_criado, p_start AS inicio, v_end AS fim, v_total_min AS duracao_minutos;
END$$
DELIMITER ;

-- Trigger: se itens do agendamento mudarem, reajusta data_hora_fim
-- (mantém consistência caso alguém insira detalhes manualmente)
DROP TRIGGER IF EXISTS trg_after_det_insert_update;
DELIMITER $$
CREATE TRIGGER trg_after_det_insert_update
AFTER INSERT ON agendamento_detalhes
FOR EACH ROW
BEGIN
  DECLARE v_sum_min INT;
  DECLARE v_new_end DATETIME;
  SELECT COALESCE(SUM(s.tempo_estimado_min),0)
    INTO v_sum_min
  FROM agendamento_detalhes d
  JOIN servicos s ON s.id_servico = d.id_servico
  WHERE d.id_agendamento = NEW.id_agendamento;

  IF v_sum_min > 0 THEN
    SELECT data_hora_inicio INTO v_new_end FROM agendamentos WHERE id_agendamento = NEW.id_agendamento;
    SET v_new_end = v_new_end + INTERVAL v_sum_min MINUTE;
    UPDATE agendamentos SET data_hora_fim = v_new_end WHERE id_agendamento = NEW.id_agendamento;
  END IF;
END$$
DELIMITER ;

-- Também atualiza fim após delete de detalhe
DROP TRIGGER IF EXISTS trg_after_det_delete;
DELIMITER $$
CREATE TRIGGER trg_after_det_delete
AFTER DELETE ON agendamento_detalhes
FOR EACH ROW
BEGIN
  DECLARE v_sum_min INT;
  DECLARE v_new_end DATETIME;
  SELECT COALESCE(SUM(s.tempo_estimado_min),0)
    INTO v_sum_min
  FROM agendamento_detalhes d
  JOIN servicos s ON s.id_servico = d.id_servico
  WHERE d.id_agendamento = OLD.id_agendamento;

  IF v_sum_min > 0 THEN
    SELECT data_hora_inicio INTO v_new_end FROM agendamentos WHERE id_agendamento = OLD.id_agendamento;
    SET v_new_end = v_new_end + INTERVAL v_sum_min MINUTE;
    UPDATE agendamentos SET data_hora_fim = v_new_end WHERE id_agendamento = OLD.id_agendamento;
  ELSE
    -- Se não restarem serviços, pode definir fim igual ao início (ou cancelar)
    SELECT data_hora_inicio INTO v_new_end FROM agendamentos WHERE id_agendamento = OLD.id_agendamento;
    UPDATE agendamentos SET data_hora_fim = v_new_end WHERE id_agendamento = OLD.id_agendamento;
  END IF;
END$$
DELIMITER ;

-- Dados de exemplo (opcionais) e exemplo de uso da procedure

-- Criando alguns profissionais
INSERT INTO profissionais (nome, especialidade) VALUES
(‘Ana Silva’,’Colorista’),
(‘Mariana Souza’,’Manicure’),
(‘Camila Ribeiro’,’Cabeleireira Geral’);

-- Criando alguns serviços
INSERT INTO servicos (nome_servico, preco_base, tempo_estimado_min) VALUES
(‘Corte Infantil’, 50.00, 30),
(‘Corte Adulto’, 80.00, 45),
(‘Hidratação’, 120.00, 60),
(‘Coloração’, 200.00, 90),
(‘Manicure Simples’, 40.00, 30);

-- Criando cliente (note sexo = ‘F’ obrigatório)
INSERT INTO clientes (nome_completo, data_nascimento, telefone, email, observacoes) VALUES
(‘Dona Maria’, ‘1950-04-20’, ‘11999998888’, ‘maria@example.com’, ‘Sensível a formol’),
(‘Joana Pereira’, ‘2015-09-10’, ‘11988887777’, ‘joana.p@example.com’, NULL);

-- Exemplo de chamada da procedure:
-- JSON: lista de objetos com id_servico e opcional preco_praticado
-- Ex.: Joana (id_cliente = 2) marca Corte Infantil + Manicure com a profissional Camila (id_profissional = 3)
CALL cria_agendamento_com_itens(
  2,                      -- p_id_cliente
  3,                      -- p_id_profissional
  ‘2025-12-10 09:00:00’,  -- p_start
  JSON_ARRAY(
    JSON_OBJECT(‘id_servico’, 1),                                  -- usa preco_base do servico 1
    JSON_OBJECT(‘id_servico’, 5, ‘preco_praticado’, 35.00)         -- preco praticado custom
  )
);
