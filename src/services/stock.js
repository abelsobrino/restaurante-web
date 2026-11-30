(function () {
    const RECHAZOS_KEY = "lafonda_stock_rechazos_v4";
    const RECHAZO_TTL_MS = 60 * 1000;

    const lecturaState = {
        intentada: false,
        stockDiarioLegible: false,
        recetasLegibles: false,
        fecha: null,
        ultimoErrorStock: "",
        ultimoErrorRecetas: ""
    };

    function tienePropiedad(objeto, nombre) {
        return Boolean(objeto) && Object.hasOwn(objeto, nombre);
    }

    function aBooleano(valor) {
        if (typeof valor === "boolean") return valor;
        if (typeof valor === "number") return valor !== 0;
        if (typeof valor === "string") {
            const texto = valor.trim().toLowerCase();
            if (["true", "1", "si", "sí", "yes", "on", "activo", "disponible"].includes(texto)) return true;
            if (["false", "0", "no", "off", "", "inactivo", "agotado"].includes(texto)) return false;
        }
        return Boolean(valor);
    }

    function primerCampo(objeto, nombres) {
        for (const nombre of nombres) {
            if (tienePropiedad(objeto, nombre)) {
                return { existe: true, nombre, valor: objeto[nombre] };
            }
        }
        return { existe: false, nombre: null, valor: undefined };
    }

    function fechaLima() {
        const partes = new Intl.DateTimeFormat("en-US", {
            timeZone: "America/Lima",
            year: "numeric",
            month: "2-digit",
            day: "2-digit"
        }).formatToParts(new Date());

        const mapa = Object.fromEntries(
            partes
                .filter((parte) => parte.type !== "literal")
                .map((parte) => [parte.type, parte.value])
        );

        return `${mapa.year}-${mapa.month}-${mapa.day}`;
    }

    function leerRechazos() {
        let datos = {};

        try {
            datos = JSON.parse(sessionStorage.getItem(RECHAZOS_KEY) || "{}") || {};
        } catch {
            datos = {};
        }

        const ahora = Date.now();
        const hoy = fechaLima();
        let cambio = false;

        for (const [id, registro] of Object.entries(datos)) {
            const vencido = !registro || registro.fecha !== hoy || Number(registro.hasta || 0) <= ahora;
            if (vencido) {
                delete datos[id];
                cambio = true;
            }
        }

        if (cambio) {
            sessionStorage.setItem(RECHAZOS_KEY, JSON.stringify(datos));
        }

        return datos;
    }

    function estaRechazado(id) {
        if (id === null || id === undefined) return false;
        return Boolean(leerRechazos()[String(Number(id))]);
    }

    function marcarRechazo(id, mensaje) {
        const numero = Number(id);
        if (!Number.isFinite(numero) || numero <= 0) return;

        const datos = leerRechazos();
        datos[String(numero)] = {
            fecha: fechaLima(),
            hasta: Date.now() + RECHAZO_TTL_MS,
            mensaje: String(mensaje || "Stock no disponible")
        };
        sessionStorage.setItem(RECHAZOS_KEY, JSON.stringify(datos));
    }

    function limpiarRechazo(id) {
        const datos = leerRechazos();
        const clave = String(Number(id));
        if (Object.hasOwn(datos, clave)) {
            delete datos[clave];
            sessionStorage.setItem(RECHAZOS_KEY, JSON.stringify(datos));
        }
    }

    function limpiarRechazos() {
        sessionStorage.removeItem(RECHAZOS_KEY);
    }

    // La disponibilidad se expone mediante una RPC de lectura mínima. Las tablas
    // y vistas internas NO reciben permisos SELECT para anon.
    async function prepararLecturaCatalogo() {
        lecturaState.intentada = true;
        lecturaState.fecha = fechaLima();
        lecturaState.stockDiarioLegible = false;
        lecturaState.ultimoErrorStock = "";
        if (!window.LaFondaDB?.rpc) return { lectura: null };
        try {
            const datos = await window.LaFondaDB.rpc('lf_web_disponibilidad_v1', {});
            if (!Array.isArray(datos)) throw new Error('Respuesta de stock no válida.');
            lecturaState.stockDiarioLegible = true;
            return { lectura: datos };
        } catch (error) {
            // El sitio sigue mostrando el catálogo sin divulgar datos internos;
            // la validación definitiva permanece en el servidor del pedido.
            lecturaState.ultimoErrorStock = String(error?.message || error);
            return { lectura: null };
        }
    }

    async function enriquecerCatalogo(catalogo, preparacion) {
        const resultado = preparacion ? await preparacion : await prepararLecturaCatalogo();
        const filas = Array.isArray(resultado?.lectura) ? resultado.lectura : null;
        if (!Array.isArray(catalogo?.platos)) return catalogo;
        if (!filas) {
            // En ejecución real, fallo de RPC = no vender con datos desactualizados.
            if (window.LaFondaDB?.rpc) for (const plato of catalogo.platos) {
                plato.stock_hoy = 0; plato.disponible_hoy = false;
            }
            return catalogo;
        }
        const inventario = new Map(filas.map(item => [Number(item.id), item]));
        for (const plato of catalogo.platos) {
            const registro = inventario.get(Number(plato.id));
            if (!registro) {
                // Si la RPC responde pero omite el producto, no vender con stock de caché.
                plato.stock_hoy = 0; plato.disponible_hoy = false;
                continue;
            }
            for (const campo of ['grupo_stock','unidades_por_presentacion','unidades_stock','familia_id','familia_nombre','variante_etiqueta','variante_orden','familia_publicada']) {
                if (Object.hasOwn(registro, campo)) plato[campo] = registro[campo];
            }
            if (registro.familia_publicada === false) plato.activo = false;
            if (registro.stock_hoy !== null && registro.stock_hoy !== undefined) {
                const cantidad = Number(registro.stock_hoy);
                if (Number.isFinite(cantidad)) plato.stock_hoy = Math.max(0, cantidad);
            }
            if (typeof registro.disponible_hoy === 'boolean') plato.disponible_hoy = registro.disponible_hoy;
            plato.stock_fecha = fechaLima();
        }
        return catalogo;
    }

    function camposDiarios(item) {
        const cantidad = primerCampo(item, [
            "stock_hoy",
            "stock_actual_hoy",
            "stock_diario",
            "stock_disponible_hoy",
            "disponible_hoy_cantidad",
            "cantidad_hoy"
        ]);

        const habilitado = primerCampo(item, [
            "stock_habilitado_hoy",
            "stock_activo_hoy",
            "gestiona_stock_hoy",
            "control_stock_hoy",
            "disponible_hoy"
        ]);

        const fecha = primerCampo(item, [
            "stock_fecha",
            "fecha_stock",
            "fecha_stock_hoy"
        ]);

        return { cantidad, habilitado, fecha };
    }

    function info(item) {
        if (!item) {
            return {
                publicado: false,
                confiable: true,
                controlado: true,
                cantidad: 0,
                disponible: false,
                fuente: "sin_producto",
                estado: "NO_DISPONIBLE"
            };
        }

        const publicado = item.disponible !== false && item.activo !== false && item.familia_publicada !== false;

        if (!publicado) {
            return {
                publicado: false,
                confiable: true,
                controlado: false,
                cantidad: 0,
                disponible: false,
                fuente: "publicacion",
                estado: "NO_PUBLICADO"
            };
        }

        const diarios = camposDiarios(item);
        const hayDatoDiario = diarios.cantidad.existe || diarios.habilitado.existe || diarios.fecha.existe;

        if (hayDatoDiario) {
            let habilitado = true;
            if (diarios.habilitado.existe) {
                habilitado = aBooleano(diarios.habilitado.valor);
            }

            let cantidad = null;
            if (diarios.cantidad.existe && diarios.cantidad.valor !== null && diarios.cantidad.valor !== undefined) {
                const numero = Number(diarios.cantidad.valor);
                cantidad = Number.isFinite(numero) ? Math.max(0, numero) : 0;
            }

            const disponible = habilitado && (cantidad === null || cantidad > 0);

            if (disponible && item.id !== null && item.id !== undefined) {
                limpiarRechazo(item.id);
            }

            return {
                publicado: true,
                confiable: true,
                controlado: true,
                cantidad,
                disponible,
                fuente: "stock_diario",
                estado: disponible ? "DISPONIBLE" : "AGOTADO"
            };
        }

        if (estaRechazado(item.id)) {
            return {
                publicado: true,
                confiable: true,
                controlado: true,
                cantidad: 0,
                disponible: false,
                fuente: "servidor",
                estado: "RECHAZADO_SERVIDOR"
            };
        }

        return {
            publicado: true,
            confiable: false,
            controlado: false,
            cantidad: null,
            disponible: true,
            fuente: "no_expuesta",
            estado: "DESCONOCIDO"
        };
    }

    function buscarPlato(catalogo, id) {
        return (catalogo?.platos || []).find(
            (plato) => Number(plato.id) === Number(id)
        ) || null;
    }

    function buscarCombo(catalogo, id) {
        return (catalogo?.combos || []).find(
            (combo) => Number(combo.id) === Number(id)
        ) || null;
    }

    function validarPlato(producto, catalogo) {
        const plato = buscarPlato(catalogo, producto.id);

        if (!plato) {
            return {
                ok: false,
                mensaje: `${producto.nombre || "El producto"} ya no está disponible en la carta.`
            };
        }

        const stock = info(plato);
        const cantidadPedida = Math.max(1, Number(producto.cantidad || producto.qty || 1));

        if (!stock.publicado) {
            return {
                ok: false,
                mensaje: `${plato.nombre || producto.nombre || "El producto"} ya no está disponible.`
            };
        }

        if (stock.confiable && !stock.disponible) {
            return {
                ok: false,
                mensaje: `${plato.nombre || producto.nombre || "El producto"} no tiene stock operativo disponible hoy.`
            };
        }

        if (stock.confiable && stock.cantidad !== null && cantidadPedida > stock.cantidad) {
            return {
                ok: false,
                mensaje: `${plato.nombre || producto.nombre || "El producto"}: solicitaste ${cantidadPedida}, pero hoy quedan ${stock.cantidad}.`
            };
        }

        return { ok: true, plato, stock };
    }

    function validarCombo(producto, catalogo) {
        const combo = buscarCombo(catalogo, producto.id);

        if (!combo || combo.activo === false) {
            return {
                ok: false,
                mensaje: `${producto.nombre || "El combo"} ya no está disponible.`
            };
        }

        const cantidadCombos = Math.max(1, Number(producto.cantidad || producto.qty || 1));
        const componentes = Array.isArray(combo.items) ? combo.items : [];

        for (const componente of componentes) {
            const platoId = componente.plato_id ?? componente.id;
            if (platoId === null || platoId === undefined) continue;

            const plato = buscarPlato(catalogo, platoId);
            if (!plato) continue;

            const stock = info(plato);
            const porCombo = Math.max(1, Number(componente.cantidad || 1));
            const requerido = porCombo * cantidadCombos;

            if (!stock.publicado || (stock.confiable && !stock.disponible)) {
                return {
                    ok: false,
                    mensaje: `${combo.nombre || producto.nombre || "El combo"} no está disponible porque ${plato.nombre || "uno de sus componentes"} no tiene stock operativo hoy.`
                };
            }

            if (stock.confiable && stock.cantidad !== null && requerido > stock.cantidad) {
                return {
                    ok: false,
                    mensaje: `${combo.nombre || producto.nombre || "El combo"}: no hay stock suficiente de ${plato.nombre}.`
                };
            }
        }

        return { ok: true, combo };
    }

    function validarProducto(producto, catalogo) {
        const tipo = String(producto?.tipo || "PLATO").toUpperCase();

        if (tipo === "PLATO" || tipo === "PERSONALIZADO") {
            return validarPlato(producto, catalogo);
        }

        if (tipo === "COMBO") {
            const r = validarProductos([producto], catalogo);
            return r.ok ? { ok: true, combo: buscarCombo(catalogo, producto.id) } : { ok: false, mensaje: r.errores[0] };
        }

        return { ok: true };
    }

    // Agrega demanda por ID y por familia; incluye componentes de combos y extras.
    function validarProductos(productos, catalogo) {
        const errores = [];
        const demanda = new Map();
        const grupos = new Map();
        const sumar = (id, cantidad) => {
            if (!Number.isSafeInteger(cantidad) || cantidad <= 0) {
                errores.push("Cantidad de producto inválida."); return;
            }
            demanda.set(String(id), (demanda.get(String(id)) || 0) + cantidad);
        };
        for (const producto of productos || []) {
            const tipo = String(producto?.tipo || "PLATO").toUpperCase();
            const cantidad = Number(producto.cantidad ?? producto.qty ?? 1);
            if (!Number.isSafeInteger(cantidad) || cantidad <= 0) { errores.push("Cantidad de producto inválida."); continue; }
            if (tipo === "COMBO") {
                const combo = buscarCombo(catalogo, producto.id);
                if (!combo || combo.activo === false || !Array.isArray(combo.items) || !combo.items.length) {
                    errores.push(`${producto.nombre || "El combo"} no tiene componentes disponibles.`); continue;
                }
                for (const componente of combo.items) {
                    const id = componente.plato_id ?? componente.id;
                    const unidades = Number(componente.cantidad ?? 1);
                    if (id == null || !Number.isSafeInteger(unidades) || unidades <= 0) { errores.push("Componente de combo inválido."); continue; }
                    sumar(id, unidades * cantidad);
                }
            } else if (tipo === "PLATO" || tipo === "PERSONALIZADO") sumar(producto.id, cantidad);
            else errores.push("Tipo de producto no disponible.");
        }
        for (const [id, cantidad] of demanda) {
            const r = validarPlato({id, cantidad}, catalogo);
            if (!r.ok) { errores.push(r.mensaje); continue; }
            const p = r.plato;
            if (p.grupo_stock == null) continue;
            const factor = Number(p.unidades_por_presentacion);
            const saldo = Number(p.unidades_stock);
            if (!Number.isSafeInteger(factor) || factor <= 0 || p.unidades_stock == null || !Number.isSafeInteger(saldo) || saldo < 0) {
                errores.push("No se pudo verificar el stock compartido."); continue;
            }
            const clave = String(p.grupo_stock);
            const g = grupos.get(clave) || { demanda: 0, saldo, nombre: p.familia_nombre || p.nombre || "familia" };
            g.demanda += cantidad * factor;
            g.saldo = Math.min(g.saldo, saldo);
            grupos.set(clave, g);
        }
        for (const g of grupos.values()) {
            if (!Number.isSafeInteger(g.demanda) || g.demanda > g.saldo)
                errores.push(`${g.nombre}: stock compartido insuficiente (solicitas ${g.demanda} unidades base y quedan ${g.saldo}).`);
        }
        return { ok: errores.length === 0, errores };
    }

    function esErrorStockServidor(error) {
        const mensaje = String(error?.message || error || "").toLowerCase();
        return /stock|agotad|sin disponibilidad|no tiene disponibilidad|sin existencias/.test(mensaje);
    }

    function registrarErrorServidor(error, productos = []) {
        const mensaje = String(error?.message || error || "");

        if (!esErrorStockServidor(error)) {
            return { esStock: false, ids: [], mensaje };
        }

        const ids = new Set();
        const patrones = [
            /plato\s+(\d+)/gi,
            /plato[_\s-]?id(?:\s*[:#])?\s*(\d+)/gi,
            /producto\s+(\d+)/gi
        ];

        for (const patron of patrones) {
            let coincidencia;
            while ((coincidencia = patron.exec(mensaje)) !== null) {
                ids.add(Number(coincidencia[1]));
            }
        }

        if (!ids.size && productos.length === 1) {
            const unico = productos[0];
            const tipo = String(unico?.tipo || "PLATO").toUpperCase();
            if (tipo === "PLATO" || tipo === "PERSONALIZADO") {
                ids.add(Number(unico.id));
            }
        }

        ids.forEach((id) => marcarRechazo(id, mensaje));

        return {
            esStock: true,
            ids: Array.from(ids),
            mensaje
        };
    }

    function describirFuente(item) {
        const estado = info(item);
        if (estado.fuente === "stock_diario") return "Stock diario compartido con escritorio";
        if (estado.fuente === "servidor") return "Validación del servidor";
        if (estado.fuente === "publicacion") return "Estado del catálogo";
        return "Validación final del servidor";
    }

    function estadoLectura() {
        return { ...lecturaState };
    }

    window.LaFondaStock = {
        info,
        buscarPlato,
        buscarCombo,
        validarProducto,
        validarProductos,
        enriquecerCatalogo,
        prepararLecturaCatalogo,
        registrarErrorServidor,
        esErrorStockServidor,
        estaRechazado,
        limpiarRechazo,
        limpiarRechazos,
        describirFuente,
        estadoLectura
    };
})();
