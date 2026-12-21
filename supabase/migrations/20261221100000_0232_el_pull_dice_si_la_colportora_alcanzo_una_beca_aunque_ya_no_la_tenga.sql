-- ============================================================================
-- 0232 · El pull dice si la colportora alcanzó una beca aunque ya no la tenga (beca_alcanzada_tipo)
--        (backend-supabase#388, pendiente P1 de #383 / PR #387; decidida el 20/12 por la regla R7 + R1; destraba la card
--        «alcanzada sin beca» de front-colportores-mobile#874, decisión 7 del 09/12, y la card 33E-04 de la vista 33)
--
-- ## El caso
--
-- Lucía tuvo media beca y la alcanzó (su compra a la CES llegó a la meta). Después le quitaron la beca asignada. En «Mi cuenta»
-- tiene que seguir viendo la card alcanzada, sin etiqueta de tipo y con los libros de la compra. Con 0231 el pull le baja
-- `tipo_beca = null`, `meta_monto_ces = null` y `compra_ces`, pero nada le dice al teléfono que alguna vez alcanzó una beca, y el
-- teléfono no puede deducirlo de `compra_ces > 0`.
--
-- ## Qué hace
--
-- `beca_de_mi_inscripcion(inscripcion)` (0231) suma una clave más al jsonb que devuelve, y con ella `sync.expresion_json` la
-- lleva sola en la fila de `campania_colportor` del pull (no hace falta tocar `expresion_json`: ya concatena lo que devuelve la
-- función):
--
--   · `beca_alcanzada_tipo`: `MEDIA` | `COMPLETA` | null. Con la misma lógica que la columna del mismo nombre de
--     `becas_de_campania()` del panel (0149, 0196, 0227, 0229): lo mejor que alcanzó, aunque después le hayan cambiado el tipo o
--     la meta («Logro beca»: lo alcanzado no se pierde).
--       - alcanzada ahora: tiene tipo y meta y la compra a la CES llegó a la meta;
--       - alcanzada antes: el evento `beca_alcanzada` de `audit_log` (lo deja el trigger de 0149 antes de que el tipo o la meta
--         cambien) de esa inscripción; si hay varios, el de mayor tipo (COMPLETA > MEDIA), el más nuevo si empatan;
--       - si cumple las dos, el mayor entre el tipo de ahora y el de antes; si no cumple ninguna, null.
--     Como el resto de las claves de 0231, es de la inscripción PROPIA: para la de otra persona, o la de una campaña
--     PERMANENTE (no hay becas), va en null junto con las otras tres.
--
-- ## Lo que NO hace
--
--   · No escribe ningún dato ni agrega columnas, triggers ni tablas: no hace falta que el delta se entere de nada nuevo. El
--     tipo alcanzado cambia solo cuando cambia el tipo o la meta de la inscripción (la fila ya sube de versión por sí sola, y
--     el evento queda en la misma transacción) o cuando cambia la compra a la CES (ya la avisan los triggers de 0231).
--   · No cambia `becas_de_campania()` ni la RLS: nadie ve la beca de otra persona.
--   · No cambia quién baja qué: el pull sigue bajando solo las inscripciones propias (`columna_duenio`, 0014).
--
-- ## Los datos
--
-- No cambia ningún dato: solo cambia el cuerpo de una función. Los teléfonos que ya bajaron la inscripción con 0231 reciben la
-- clave nueva en el próximo cambio de su inscripción (o al instalar de nuevo). Un teléfono con la app vieja ignora la clave
-- extra. Lo prueba supabase/tests/0232_… y supabase/tests_migracion/0232_ok. Forward-only.
--
-- ## Para otros repos
--
--   · front-colportores-mobile#874: lee `beca_alcanzada_tipo` de la fila `campania_colportor` del pull para la card «alcanzada
--     sin beca».
--   · docs-organizacion: contrato del sync (§2, la fila de `campania_colportor` suma una clave calculada más) y
--     `esquema-datos.md`, como issue de docs aparte.
--
-- Forward-only: esta migración no se edita una vez aplicada.
-- ============================================================================

-- Mismo nombre, mismos argumentos y mismo tipo de retorno que en 0231: create or replace conserva los privilegios (solo
-- `authenticated`).
create or replace function public.beca_de_mi_inscripcion(p_inscripcion_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_cc     record;
  v_compra bigint;
  v_ahora  boolean;
  v_previo text;
begin
  select cc.id, cc.usuario_id, cc.campania_id, cc.tipo_beca, cc.meta_monto_ces
    into v_cc
    from public.campania_colportor cc
    join public.campania c on c.id = cc.campania_id
   where cc.id = p_inscripcion_id
     and cc.usuario_id = auth.uid()
     and c.tipo <> 'PERMANENTE';

  -- De otra persona, inexistente o de una campaña permanente: sin beca que mostrar.
  if not found then
    return jsonb_build_object('compra_ces', null, 'libros_faltantes', null, 'libros_de_la_compra', null,
                              'beca_alcanzada_tipo', null);
  end if;

  v_compra := public.compra_a_la_ces(v_cc.usuario_id, v_cc.campania_id);

  -- «Logro beca» (0149): alcanzada con la beca de ahora, y lo mejor que alcanzó antes de que le cambiaran el tipo o la meta
  -- (COMPLETA > MEDIA; a igual tipo, el evento más nuevo), como en becas_de_campania().
  v_ahora := v_cc.tipo_beca is not null and v_cc.meta_monto_ces is not null and v_compra >= v_cc.meta_monto_ces;
  select a.metadata ->> 'tipo_beca'
    into v_previo
    from auditoria.audit_log a
   where a.event_type = 'beca_alcanzada' and a.fila_id = v_cc.id
   order by (a.metadata ->> 'tipo_beca' = 'COMPLETA') desc, a.created_at desc, a.id desc
   limit 1;

  return jsonb_build_object(
    'compra_ces', v_compra,
    -- Como en becas_de_campania (0227): alcanzada = 0; si no, el monto que falta en libros con piso 1; sin beca, null.
    'libros_faltantes',
      case when v_cc.tipo_beca is not null and v_cc.meta_monto_ces is not null
           then case when v_compra >= v_cc.meta_monto_ces then 0
                     else case public.libros_del_monto_de_beca(v_cc.meta_monto_ces - v_compra)
                            when 0 then 1
                            else public.libros_del_monto_de_beca(v_cc.meta_monto_ces - v_compra)
                          end
                end
      end,
    -- Como en becas_de_campania (0229): los libros que cubre lo comprado, con o sin beca.
    'libros_de_la_compra', public.libros_del_monto_de_beca(v_compra),
    -- Como en becas_de_campania (0149): el mayor entre lo que alcanzó ahora y lo que ya había alcanzado.
    'beca_alcanzada_tipo',
      case when v_ahora and v_previo is not null
             then case when 'COMPLETA' in (v_cc.tipo_beca, v_previo) then 'COMPLETA' else 'MEDIA' end
           when v_ahora then v_cc.tipo_beca
           else v_previo
      end);
end;
$$;

comment on function public.beca_de_mi_inscripcion(uuid) is
  'La beca de la inscripción propia (0231, 0232; backend-supabase#383 y #388): {compra_ces, libros_faltantes, libros_de_la_compra, '
  'beca_alcanzada_tipo}, con la cuenta de becas_de_campania (0149, 0227, 0229): compra a la CES en centavos, libros que faltan '
  'para la meta (piso 1 mientras no la alcance, 0 si la alcanzó, null sin beca), libros que cubre la compra y el tipo de beca '
  'que alcanzó (MEDIA | COMPLETA, aunque después le cambien el tipo o se lo quiten: lo alcanzado no se pierde; null si nunca '
  'alcanzó una). Las cuatro en null si la inscripción no es de quien llama o es de una campaña PERMANENTE. La lee '
  'sync.expresion_json en el pull de campania_colportor.';

comment on function sync.expresion_json(regclass) is
  'Serializa una fila a jsonb con los numeric como texto. Se usa con execute format(); los '
  'nombres salen del catálogo y pasan por %I, así que no hay inyección posible. La fila de ubicacion '
  'suma unida_a_id (0051): a qué ubicación se unió, o null; no es una columna. La de producto suma `tipo` (0198): el tipo '
  'heredado derivado de la categoría, mientras la tabla local del teléfono lo exija. La de campania_colportor suma '
  'compra_ces, libros_faltantes, libros_de_la_compra (0231) y beca_alcanzada_tipo (0232): la beca calculada de la inscripción '
  'propia, lo que devuelve beca_de_mi_inscripcion(); tampoco son columnas.';
