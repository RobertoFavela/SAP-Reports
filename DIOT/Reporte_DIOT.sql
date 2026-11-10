WITH "FacturasAnticipo" AS
(
    -- Una relacion por anticipo/factura; sumar las aplicaciones de sus filas.
    SELECT
        A."BaseAbs" AS "AnticipoEntry",
        F."DocEntry" AS "FacturaEntry",
        F."DocNum" AS "FacturaNum",
        SUM(ABS(COALESCE(A."DrawnSum", 0) + COALESCE(A."Vat", 0))) AS "AplicadoML"
    FROM PCH9 A
    INNER JOIN OPCH F ON F."DocEntry" = A."DocEntry"
    WHERE A."ObjType" = '204'
        AND F."CANCELED" = 'N'
    GROUP BY A."BaseAbs", F."DocEntry", F."DocNum"
),
"FacturasAnticipoOrdenadas" AS
(
    SELECT
        A.*,
        ROW_NUMBER() OVER (
            PARTITION BY A."AnticipoEntry"
            ORDER BY A."FacturaNum", A."FacturaEntry"
        ) AS "Posicion"
    FROM "FacturasAnticipo" A
),
"ResumenFacturasAnticipo" AS
(
    SELECT
        A."AnticipoEntry",
        MAX(CASE WHEN A."Posicion" = 1 THEN A."FacturaNum" END) AS "Factura1",
        MAX(CASE WHEN A."Posicion" = 2 THEN A."FacturaNum" END) AS "Factura2",
        COUNT(*) AS "CantidadFacturas"
    FROM "FacturasAnticipoOrdenadas" A
    GROUP BY A."AnticipoEntry"
),
"CuentasCambiarias" AS
(
    -- En catalogos segmentados JDT1.Account puede ser un codigo interno.
    SELECT
        C."AcctCode",
        REPLACE(COALESCE(NULLIF(C."FormatCode", ''), C."AcctCode"), '-', '') AS "Cuenta"
    FROM OACT C
    WHERE REPLACE(COALESCE(NULLIF(C."FormatCode", ''), C."AcctCode"), '-', '')
        IN ('700201000300', '700100100000')
),
"MovimientosCambiarios" AS
(
    -- Agregar cada asiento ANTES de unir aplicaciones o articulos.
    -- Debito - credito en moneda local; no usar importes MS/ME.
    SELECT
        '46' AS "TipoFuente",
        P."DocEntry" AS "FuenteEntry",
        SUM(CASE WHEN C."Cuenta" = '700201000300'
            THEN COALESCE(J."Debit", 0) - COALESCE(J."Credit", 0) ELSE 0 END) AS "Fluctuacion",
        SUM(CASE WHEN C."Cuenta" = '700100100000'
            THEN COALESCE(J."Debit", 0) - COALESCE(J."Credit", 0) ELSE 0 END) AS "Perdida"
    FROM OVPM P
    INNER JOIN JDT1 J ON J."TransId" = P."TransId"
    INNER JOIN "CuentasCambiarias" C ON C."AcctCode" = J."Account"
    WHERE P."Canceled" = 'N'
    GROUP BY P."DocEntry"

    UNION ALL

    SELECT
        '18', F."DocEntry",
        SUM(CASE WHEN C."Cuenta" = '700201000300'
            THEN COALESCE(J."Debit", 0) - COALESCE(J."Credit", 0) ELSE 0 END),
        SUM(CASE WHEN C."Cuenta" = '700100100000'
            THEN COALESCE(J."Debit", 0) - COALESCE(J."Credit", 0) ELSE 0 END)
    FROM OPCH F
    INNER JOIN JDT1 J ON J."TransId" = F."TransId"
    INNER JOIN "CuentasCambiarias" C ON C."AcctCode" = J."Account"
    WHERE F."CANCELED" = 'N'
    GROUP BY F."DocEntry"
),
"DestinosMovimiento" AS
(
    -- Los pagos afectan sus documentos directos. Incluir todos los tipos en el
    -- denominador, aun si no se muestran, y agrupar cuotas del mismo documento.
    SELECT
        M."TipoFuente", M."FuenteEntry",
        V."InvType",
        V."DocEntry",
        SUM(ABS(COALESCE(V."SumApplied", 0))) AS "AplicadoML"
    FROM "MovimientosCambiarios" M
    INNER JOIN VPM2 V ON V."DocNum" = M."FuenteEntry"
    WHERE M."TipoFuente" = '46'
    GROUP BY M."TipoFuente", M."FuenteEntry", V."InvType", V."DocEntry"

    UNION ALL

    -- El asiento de la factura se asigna a sus anticipos, aunque la factura
    -- quede totalmente cubierta por ellos y no tenga un pago directo.
    SELECT M."TipoFuente", M."FuenteEntry", '204', A."AnticipoEntry", A."AplicadoML"
    FROM "MovimientosCambiarios" M
    INNER JOIN "FacturasAnticipo" A ON A."FacturaEntry" = M."FuenteEntry"
    WHERE M."TipoFuente" = '18'

    UNION ALL

    -- Si no tiene anticipos, su asiento corresponde a la propia factura.
    SELECT M."TipoFuente", M."FuenteEntry", '18', M."FuenteEntry", 1.0
    FROM "MovimientosCambiarios" M
    WHERE M."TipoFuente" = '18'
        AND NOT EXISTS (
            SELECT 1 FROM "FacturasAnticipo" A WHERE A."FacturaEntry" = M."FuenteEntry"
        )
),
"DistribucionDocumentos" AS
(
    SELECT
        D.*,
        SUM(D."AplicadoML") OVER (PARTITION BY D."TipoFuente", D."FuenteEntry") AS "TotalAplicadoML",
        SUM(D."AplicadoML") OVER (
            PARTITION BY D."TipoFuente", D."FuenteEntry"
            ORDER BY D."InvType", D."DocEntry"
            ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
        ) AS "AcumuladoML",
        COUNT(*) OVER (PARTITION BY D."TipoFuente", D."FuenteEntry") AS "CantidadDocumentos"
    FROM "DestinosMovimiento" D
),
"AfectacionMovimientoDocumento" AS
(
    -- Cada asiento se reparte por importe aplicado absoluto ML.
    -- La diferencia de acumulados redondeados conserva los centavos del asiento.
    SELECT
        D."TipoFuente", D."FuenteEntry",
        D."InvType",
        D."DocEntry",
        ROUND(M."Fluctuacion" * D."AcumuladoML" / NULLIF(D."TotalAplicadoML", 0), 2)
            - ROUND(M."Fluctuacion" * (D."AcumuladoML" - D."AplicadoML")
                / NULLIF(D."TotalAplicadoML", 0), 2) AS "Fluctuacion",
        ROUND(M."Perdida" * D."AcumuladoML" / NULLIF(D."TotalAplicadoML", 0), 2)
            - ROUND(M."Perdida" * (D."AcumuladoML" - D."AplicadoML")
                / NULLIF(D."TotalAplicadoML", 0), 2) AS "Perdida",
        CASE WHEN D."CantidadDocumentos" > 1 THEN 1 ELSE 0 END AS "Prorrateado",
        CASE WHEN D."TotalAplicadoML" = 0
            AND (M."Fluctuacion" <> 0 OR M."Perdida" <> 0)
            THEN 1 ELSE 0 END AS "SinBase"
    FROM "DistribucionDocumentos" D
    INNER JOIN "MovimientosCambiarios" M ON M."TipoFuente" = D."TipoFuente"
        AND M."FuenteEntry" = D."FuenteEntry"
),
"LineasDocumento" AS
(
    SELECT '18' AS "InvType", L."DocEntry", L."LineNum",
        ABS(COALESCE(L."LineTotal", 0) + COALESCE(L."VatSum", 0)) AS "PesoLinea"
    FROM PCH1 L
    UNION ALL
    SELECT '204', L."DocEntry", L."LineNum",
        ABS(COALESCE(L."LineTotal", 0) + COALESCE(L."VatSum", 0))
    FROM DPO1 L
),
"PesosLineasDocumento" AS
(
    SELECT L.*,
        SUM(L."PesoLinea") OVER (PARTITION BY L."InvType", L."DocEntry") AS "TotalPesoLineas"
    FROM "LineasDocumento" L
),
"PesosRenglonesPago" AS
(
    -- Repartir por aplicacion/cuota y por valor absoluto de linea con IVA.
    -- Si todas las lineas valen cero, se reparte por igual entre ellas.
    SELECT
        V."DocNum" AS "PagoEntry", V."InvoiceId", V."InvType", V."DocEntry", L."LineNum",
        ABS(COALESCE(V."SumApplied", 0))
            * CASE WHEN L."TotalPesoLineas" > 0 THEN L."PesoLinea" ELSE 1 END AS "PesoRenglon"
    FROM VPM2 V
    INNER JOIN OVPM P ON P."DocEntry" = V."DocNum"
    LEFT JOIN "PesosLineasDocumento" L
        ON L."InvType" = V."InvType" AND L."DocEntry" = V."DocEntry"
    WHERE V."InvType" IN ('18', '204')
        AND P."Canceled" = 'N'
),
"DistribucionRenglones" AS
(
    -- Un asiento de pago solo se distribuye en las filas de ese pago.
    -- Un asiento de factura se distribuye entre TODOS los pagos vigentes del
    -- destino: no se repite por cada pago parcial, cuota o linea del documento.
    SELECT R.*, A."TipoFuente", A."FuenteEntry", A."Fluctuacion", A."Perdida",
        A."Prorrateado", A."SinBase",
        SUM(R."PesoRenglon") OVER (
            PARTITION BY A."TipoFuente", A."FuenteEntry", R."InvType", R."DocEntry"
        ) AS "TotalPeso",
        SUM(R."PesoRenglon") OVER (
            PARTITION BY A."TipoFuente", A."FuenteEntry", R."InvType", R."DocEntry"
            ORDER BY R."PagoEntry", R."InvoiceId", R."LineNum"
            ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
        ) AS "PesoAcumulado"
    FROM "PesosRenglonesPago" R
    INNER JOIN "AfectacionMovimientoDocumento" A
        ON A."InvType" = R."InvType" AND A."DocEntry" = R."DocEntry"
        AND (A."TipoFuente" = '18' OR A."FuenteEntry" = R."PagoEntry")
),
"AfectacionMovimientoRenglon" AS
(
    SELECT R."PagoEntry", R."InvoiceId", R."InvType", R."DocEntry", R."LineNum",
        CASE WHEN R."SinBase" = 1 THEN NULL
            WHEN COALESCE(R."TotalPeso", 0) = 0 THEN 0
            ELSE ROUND(COALESCE(R."Fluctuacion", 0) * R."PesoAcumulado" / R."TotalPeso", 2)
                - ROUND(COALESCE(R."Fluctuacion", 0) * (R."PesoAcumulado" - R."PesoRenglon")
                    / R."TotalPeso", 2)
        END AS "Fluctuacion",
        CASE WHEN R."SinBase" = 1 THEN NULL
            WHEN COALESCE(R."TotalPeso", 0) = 0 THEN 0
            ELSE ROUND(COALESCE(R."Perdida", 0) * R."PesoAcumulado" / R."TotalPeso", 2)
                - ROUND(COALESCE(R."Perdida", 0) * (R."PesoAcumulado" - R."PesoRenglon")
                    / R."TotalPeso", 2)
        END AS "Perdida",
        R."Prorrateado",
        CASE WHEN R."SinBase" = 1 OR (COALESCE(R."TotalPeso", 0) = 0
            AND (COALESCE(R."Fluctuacion", 0) <> 0 OR COALESCE(R."Perdida", 0) <> 0))
            THEN 1 ELSE 0 END AS "SinBase"
    FROM "DistribucionRenglones" R
),
"AfectacionRenglon" AS
(
    -- Sumar las contribuciones de distintos asientos ya repartidas, sin
    -- multiplicarlas al enlazar el resultado al detalle final.
    SELECT
        R."PagoEntry", R."InvoiceId", R."InvType", R."DocEntry", R."LineNum",
        CASE WHEN MAX(R."SinBase") = 0 THEN SUM(R."Fluctuacion") END AS "Fluctuacion",
        CASE WHEN MAX(R."SinBase") = 0 THEN SUM(R."Perdida") END AS "Perdida",
        MAX(CASE WHEN R."Fluctuacion" <> 0 OR R."Perdida" <> 0
            THEN R."Prorrateado" ELSE 0 END) AS "Prorrateado",
        MAX(R."SinBase") AS "SinBase"
    FROM "AfectacionMovimientoRenglon" R
    GROUP BY R."PagoEntry", R."InvoiceId", R."InvType", R."DocEntry", R."LineNum"
)
SELECT
    -- DATOS GENERALES (Factura o Anticipo)
    OCRD."CardCode" AS "Proveedor",
    OCRD."CardName" AS "Nombre",
    OCRD."LicTradNum" AS "RFC",
    
    -- DOCUMENTO ORIGEN
    COALESCE(OPCH."DocNum", ODPO."DocNum") AS "No Doc",
    CASE 
        WHEN OPCH."DocNum" IS NOT NULL THEN 'Factura'
        WHEN ODPO."DocNum" IS NOT NULL THEN 'Anticipo'
        ELSE 'Otro'
    END AS "Tipo Doc",
    CASE COALESCE(OPCH."DocStatus", ODPO."DocStatus")
        WHEN 'O' THEN 'Abierto'
        WHEN 'C' THEN 'Cerrado'
        ELSE 'Sin estado'
    END AS "Estado Documento",
    FA."Factura1" AS "Factura Anticipo 1",
    FA."Factura2" AS "Factura Anticipo 2",
    CASE WHEN VPM2."InvType" = '204'
        THEN COALESCE(FA."CantidadFacturas", 0)
    END AS "Cantidad Facturas Anticipo",
    COALESCE(OPCH."U_UDF_UUID", ODPO."U_UDF_UUID") AS "UUID",
    COALESCE(OPCH."DocDate", ODPO."DocDate") AS "Fecha Doc",
    
    -- LINEAS
    COALESCE(PCH1."ItemCode", DPO1."ItemCode") AS "ItemCode",
    OITM."ItmsGrpCod", 
    COALESCE(PCH1."Dscription", DPO1."Dscription") AS "Descripcion",
    
    ROUND(
        CASE
            WHEN COALESCE(OPCH."DocCur", ODPO."DocCur") = 'USD' THEN
                COALESCE(PCH1."TotalFrgn", DPO1."TotalFrgn")
                * (VPM2."AppliedFC" / NULLIF(COALESCE(OPCH."DocTotalFC", ODPO."DocTotalFC"), 0))
                * NULLIF(TC_PAGO."Rate", 0)
            ELSE
                COALESCE(PCH1."LineTotal", DPO1."LineTotal") * (VPM2."SumApplied" / NULLIF(COALESCE(OPCH."DocTotal", ODPO."DocTotal"), 0))
        END
    , 2) AS "Subtotal Proporcional",

    ROUND(
        CASE
            WHEN COALESCE(OPCH."DocCur", ODPO."DocCur") = 'USD' THEN
                COALESCE(PCH1."VatSumFrgn", DPO1."VatSumFrgn")
                * (VPM2."AppliedFC" / NULLIF(COALESCE(OPCH."DocTotalFC", ODPO."DocTotalFC"), 0))
                * NULLIF(TC_PAGO."Rate", 0)
            ELSE
                COALESCE(PCH1."VatSum", DPO1."VatSum") * (VPM2."SumApplied" / NULLIF(COALESCE(OPCH."DocTotal", ODPO."DocTotal"), 0))
        END
    , 2) AS "IVA Proporcional",

    COALESCE(PCH1."VatPrcnt", DPO1."VatPrcnt") AS "Tasa IVA",

    -- PAGO
    OVPM."DocNum" AS "No Pago",
    OVPM."DocDate" AS "Fecha Pago",
    COALESCE(OPCH."DocCur", ODPO."DocCur") AS "Moneda Doc",
    NULLIF(TC_PAGO."Rate", 0) AS "Tipo de Cambio Pago",
    CASE
        WHEN COALESCE(OPCH."DocCur", ODPO."DocCur") = 'USD' THEN
            ROUND(VPM2."AppliedFC" * NULLIF(TC_PAGO."Rate", 0), 2)
        ELSE VPM2."SumApplied"
    END AS "Monto Aplicado al Doc",

    -- Asientos de pagos + asientos de facturas asignados a este renglon.
    -- Sin movimientos y pagos cancelados: cero; reparto imposible: NULL.
    CASE WHEN COALESCE(AR."SinBase", 0) = 0 THEN COALESCE(AR."Fluctuacion", 0)
    END AS "Dif. Fluctuacion 7002-010-003-00",
    CASE WHEN COALESCE(AR."SinBase", 0) = 0 THEN COALESCE(AR."Perdida", 0)
    END AS "Perdida Cambiaria 7001-001-000-00",
    CASE
        WHEN AR."SinBase" = 1 THEN 'No se pudo repartir'
        WHEN COALESCE(AR."Fluctuacion", 0) = 0 AND COALESCE(AR."Perdida", 0) = 0 THEN NULL
        WHEN AR."Prorrateado" = 1 THEN 'Repartido proporcionalmente'
        ELSE 'Directo'
    END AS "Asignacion Cambiaria",

    CASE 
        WHEN OVPM."Canceled" IN ('Y', 'C') THEN 'Cancelado'
        ELSE 'Vigente'
    END AS "Estado Pago"

FROM OVPM
    INNER JOIN VPM2 ON OVPM."DocEntry" = VPM2."DocNum"
    -- Unión con Facturas
    LEFT JOIN OPCH ON VPM2."DocEntry" = OPCH."DocEntry" AND VPM2."InvType" = '18'
    LEFT JOIN PCH1 ON OPCH."DocEntry" = PCH1."DocEntry"
    
    -- Unión con Anticipos
    LEFT JOIN ODPO ON VPM2."DocEntry" = ODPO."DocEntry" AND VPM2."InvType" = '204'
    LEFT JOIN DPO1 ON ODPO."DocEntry" = DPO1."DocEntry"
    -- No enlazar DPO5: sus multiples retenciones pueden duplicar el detalle.
    LEFT JOIN "ResumenFacturasAnticipo" FA ON FA."AnticipoEntry" = ODPO."DocEntry"
    LEFT JOIN "AfectacionRenglon" AR ON AR."PagoEntry" = OVPM."DocEntry"
        AND AR."InvoiceId" = VPM2."InvoiceId"
        AND AR."InvType" = VPM2."InvType" AND AR."DocEntry" = VPM2."DocEntry"
        AND COALESCE(AR."LineNum", -1) = COALESCE(PCH1."LineNum", DPO1."LineNum", -1)

    -- Tipo de cambio USD del dia del pago, incluso si se liquido en pesos.
    LEFT JOIN ORTT TC_PAGO ON TC_PAGO."RateDate" = OVPM."DocDate"
        AND TC_PAGO."Currency" = 'USD'
        AND COALESCE(OPCH."DocCur", ODPO."DocCur") = 'USD'

    INNER JOIN OCRD ON OVPM."CardCode" = OCRD."CardCode"
    
    -- Items
    LEFT JOIN OITM ON PCH1."ItemCode" = OITM."ItemCode"

    LEFT JOIN OITB ON OITM."ItmsGrpCod" = OITB."ItmsGrpCod"

WHERE VPM2."InvType" IN ('18', '204') -- Filtra solo Facturas y Anticipos

ORDER BY OVPM."DocDate" DESC;
