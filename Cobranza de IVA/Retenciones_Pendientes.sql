/* SELECT FROM "OPCH" T0 WHERE T0."DocDate" >= [%0] AND T0."DocDate" <= [%1]; */

SELECT
    'FACTURA' AS "TIPO DOCUMENTO",

    -- FACTURA
    OPCH."DocDate" AS "FECHA FACTURA",
    OPCH."DocNum" AS "FOLIO FACTURA",
    OPCH."DocEntry" AS "ID FACTURA",
    OPCH."U_UDF_UUID" AS "FOLIO FISCAL(UUID)",

    -- PROVEEDOR
    OCRD."LicTradNum" AS "RFC",
    OCRD."CardName" AS "PROVEEDOR",
    OPCH."Comments" AS "CONCEPTO",

    -- CALCULOS PROPORCIONALES AL SALDO PENDIENTE AL CORTE
    ROUND(
        (
            OPCH."DocTotal" - COALESCE(OPCH."VatSum", 0)
            - (COALESCE(RET."Retencion 1", 0) + COALESCE(RET."Retencion 2", 0) + COALESCE(RET."Retencion 3", 0)
            + COALESCE(RET."Retencion 4", 0) + COALESCE(RET."Retencion 5", 0) + COALESCE(RET."Retencion 6", 0))
        )
        * ((OPCH."DocTotal" - COALESCE(OPCH."PaidToDate", 0) + COALESCE(PAGOS_POSTERIORES."Importe", 0)) / NULLIF(OPCH."DocTotal", 0)),
        2
    ) AS "IMPORTE SUBTOTAL",
    ROUND(OPCH."VatSum" * ((OPCH."DocTotal" - COALESCE(OPCH."PaidToDate", 0) + COALESCE(PAGOS_POSTERIORES."Importe", 0)) / NULLIF(OPCH."DocTotal", 0)), 2) AS "IVA",
    ROUND(OPCH."DocTotal" * ((OPCH."DocTotal" - COALESCE(OPCH."PaidToDate", 0) + COALESCE(PAGOS_POSTERIORES."Importe", 0)) / NULLIF(OPCH."DocTotal", 0)), 2) AS "TOTAL",
    CAST(NULL AS INTEGER) AS "FOLIO PAGO",
    CAST(NULL AS DATE) AS "FECHA PAGO",

    -- RETENCIONES
    ROUND(COALESCE(RET."Retencion 1", 0) * ((OPCH."DocTotal" - COALESCE(OPCH."PaidToDate", 0) + COALESCE(PAGOS_POSTERIORES."Importe", 0)) / NULLIF(OPCH."DocTotal", 0)), 2) AS "ISR SERVICIOS PROFESIONALES (HONORARIOS)",
    ROUND(COALESCE(RET."Retencion 2", 0) * ((OPCH."DocTotal" - COALESCE(OPCH."PaidToDate", 0) + COALESCE(PAGOS_POSTERIORES."Importe", 0)) / NULLIF(OPCH."DocTotal", 0)), 2) AS "ISR RESICO",
    ROUND(COALESCE(RET."Retencion 3", 0) * ((OPCH."DocTotal" - COALESCE(OPCH."PaidToDate", 0) + COALESCE(PAGOS_POSTERIORES."Importe", 0)) / NULLIF(OPCH."DocTotal", 0)), 2) AS "ISR POR ARRENDAMIENTO",
    ROUND(COALESCE(RET."Retencion 4", 0) * ((OPCH."DocTotal" - COALESCE(OPCH."PaidToDate", 0) + COALESCE(PAGOS_POSTERIORES."Importe", 0)) / NULLIF(OPCH."DocTotal", 0)), 2) AS "IVA RETENIDO FLETES",
    ROUND(COALESCE(RET."Retencion 5", 0) * ((OPCH."DocTotal" - COALESCE(OPCH."PaidToDate", 0) + COALESCE(PAGOS_POSTERIORES."Importe", 0)) / NULLIF(OPCH."DocTotal", 0)), 2) AS "IVA RETENIDO SERVICIOS PROFESIONALES",
    ROUND(COALESCE(RET."Retencion 6", 0) * ((OPCH."DocTotal" - COALESCE(OPCH."PaidToDate", 0) + COALESCE(PAGOS_POSTERIORES."Importe", 0)) / NULLIF(OPCH."DocTotal", 0)), 2) AS "IVA RETENIDO POR ARRENDAMIENTO",

    CASE
        WHEN COALESCE(RET."Retencion 1", 0) <> 0
          OR COALESCE(RET."Retencion 2", 0) <> 0
          OR COALESCE(RET."Retencion 3", 0) <> 0
          OR COALESCE(RET."Retencion 4", 0) <> 0
          OR COALESCE(RET."Retencion 5", 0) <> 0
          OR COALESCE(RET."Retencion 6", 0) <> 0
        THEN 'SI'
        ELSE 'NO'
    END AS "RETENCION",

    CASE
        WHEN OPCH."DocTotal" - COALESCE(OPCH."PaidToDate", 0) > 0
            AND COALESCE(PAGOS_POSTERIORES."Importe", 0) > 0
        THEN 'PENDIENTE CON PAGOS POSTERIORES AL CORTE'
        WHEN OPCH."DocTotal" - COALESCE(OPCH."PaidToDate", 0) > 0
        THEN 'PENDIENTE DE PAGO'
        ELSE 'PAGADO DESPUES DEL CORTE'
    END AS "ESTADO DE PAGO",
    
    -- TOTAL ORIGINAL DE RETENCIONES, SIN APLICAR LA PROPORCION
    ROUND(COALESCE(RET."Retencion 1", 0) + COALESCE(RET."Retencion 2", 0)
        + COALESCE(RET."Retencion 3", 0) + COALESCE(RET."Retencion 4", 0)
        + COALESCE(RET."Retencion 5", 0) + COALESCE(RET."Retencion 6", 0), 2) AS "TOTAL RETENCION DOCUMENTO"

FROM OPCH
    -- PAGOS POSTERIORES A LA FECHA DE CORTE
    LEFT JOIN (
        SELECT
            VPM2."DocEntry",
            SUM(VPM2."SumApplied") AS "Importe"
        FROM VPM2
            INNER JOIN OVPM ON OVPM."DocEntry" = VPM2."DocNum"
                AND OVPM."Canceled" = 'N'
        WHERE VPM2."InvType" = '18'
            AND OVPM."DocDate" > '[%1]'
        GROUP BY VPM2."DocEntry"
    ) PAGOS_POSTERIORES ON PAGOS_POSTERIORES."DocEntry" = OPCH."DocEntry"

    LEFT JOIN (
        SELECT
            PCH5."AbsEntry",
            SUM(CASE WHEN PCH5."WTCode" = '2V' THEN PCH5."WTAmnt" ELSE 0 END) AS "Retencion 1",
            SUM(CASE WHEN PCH5."WTCode" = '1I' THEN PCH5."WTAmnt" ELSE 0 END) AS "Retencion 2",
            SUM(CASE WHEN PCH5."WTCode" = '1V' THEN PCH5."WTAmnt" ELSE 0 END) AS "Retencion 3",
            SUM(CASE WHEN PCH5."WTCode" = 'FV' THEN PCH5."WTAmnt" ELSE 0 END) AS "Retencion 4",
            SUM(CASE WHEN PCH5."WTCode" = '4V' THEN PCH5."WTAmnt" ELSE 0 END) AS "Retencion 5",
            SUM(CASE WHEN PCH5."WTCode" = '3V' THEN PCH5."WTAmnt" ELSE 0 END) AS "Retencion 6"
        FROM PCH5
        GROUP BY PCH5."AbsEntry"
    ) RET ON OPCH."DocEntry" = RET."AbsEntry"

    LEFT JOIN OCRD ON OCRD."CardCode" = OPCH."CardCode"

WHERE OPCH."DocDate" BETWEEN '[%0]' AND '[%1]'
    AND OPCH."CANCELED" = 'N'
    AND OPCH."DocTotal" - COALESCE(OPCH."PaidToDate", 0) + COALESCE(PAGOS_POSTERIORES."Importe", 0) > 0

UNION ALL

SELECT
    'ANTICIPO' AS "TIPO DOCUMENTO",

    -- FACTURA DE ANTICIPO
    ODPO."DocDate" AS "FECHA FACTURA",
    ODPO."DocNum" AS "FOLIO FACTURA",
    ODPO."DocEntry" AS "ID FACTURA",
    ODPO."U_UDF_UUID" AS "FOLIO FISCAL(UUID)",

    -- PROVEEDOR
    OCRD."LicTradNum" AS "RFC",
    OCRD."CardName" AS "PROVEEDOR",
    ODPO."Comments" AS "CONCEPTO",

    -- CALCULOS PROPORCIONALES AL SALDO PENDIENTE AL CORTE
    ROUND(
        (
            ODPO."DocTotal" - COALESCE(ODPO."VatSum", 0)
            - (COALESCE(RET."Retencion 1", 0) + COALESCE(RET."Retencion 2", 0) + COALESCE(RET."Retencion 3", 0)
            + COALESCE(RET."Retencion 4", 0) + COALESCE(RET."Retencion 5", 0) + COALESCE(RET."Retencion 6", 0))
        )
        * ((ODPO."DocTotal" - COALESCE(ODPO."PaidToDate", 0) + COALESCE(PAGOS_POSTERIORES."Importe", 0)) / NULLIF(ODPO."DocTotal", 0)),
        2
    ) AS "IMPORTE SUBTOTAL",
    ROUND(ODPO."VatSum" * ((ODPO."DocTotal" - COALESCE(ODPO."PaidToDate", 0) + COALESCE(PAGOS_POSTERIORES."Importe", 0)) / NULLIF(ODPO."DocTotal", 0)), 2) AS "IVA",
    ROUND(ODPO."DocTotal" * ((ODPO."DocTotal" - COALESCE(ODPO."PaidToDate", 0) + COALESCE(PAGOS_POSTERIORES."Importe", 0)) / NULLIF(ODPO."DocTotal", 0)), 2) AS "TOTAL",
    CAST(NULL AS INTEGER) AS "FOLIO PAGO",
    CAST(NULL AS DATE) AS "FECHA PAGO",

    -- RETENCIONES
    ROUND(COALESCE(RET."Retencion 1", 0) * ((ODPO."DocTotal" - COALESCE(ODPO."PaidToDate", 0) + COALESCE(PAGOS_POSTERIORES."Importe", 0)) / NULLIF(ODPO."DocTotal", 0)), 2) AS "ISR SERVICIOS PROFESIONALES (HONORARIOS)",
    ROUND(COALESCE(RET."Retencion 2", 0) * ((ODPO."DocTotal" - COALESCE(ODPO."PaidToDate", 0) + COALESCE(PAGOS_POSTERIORES."Importe", 0)) / NULLIF(ODPO."DocTotal", 0)), 2) AS "ISR RESICO",
    ROUND(COALESCE(RET."Retencion 3", 0) * ((ODPO."DocTotal" - COALESCE(ODPO."PaidToDate", 0) + COALESCE(PAGOS_POSTERIORES."Importe", 0)) / NULLIF(ODPO."DocTotal", 0)), 2) AS "ISR POR ARRENDAMIENTO",
    ROUND(COALESCE(RET."Retencion 4", 0) * ((ODPO."DocTotal" - COALESCE(ODPO."PaidToDate", 0) + COALESCE(PAGOS_POSTERIORES."Importe", 0)) / NULLIF(ODPO."DocTotal", 0)), 2) AS "IVA RETENIDO FLETES",
    ROUND(COALESCE(RET."Retencion 5", 0) * ((ODPO."DocTotal" - COALESCE(ODPO."PaidToDate", 0) + COALESCE(PAGOS_POSTERIORES."Importe", 0)) / NULLIF(ODPO."DocTotal", 0)), 2) AS "IVA RETENIDO SERVICIOS PROFESIONALES",
    ROUND(COALESCE(RET."Retencion 6", 0) * ((ODPO."DocTotal" - COALESCE(ODPO."PaidToDate", 0) + COALESCE(PAGOS_POSTERIORES."Importe", 0)) / NULLIF(ODPO."DocTotal", 0)), 2) AS "IVA RETENIDO POR ARRENDAMIENTO",
  
    CASE
        WHEN COALESCE(RET."Retencion 1", 0) <> 0
          OR COALESCE(RET."Retencion 2", 0) <> 0
          OR COALESCE(RET."Retencion 3", 0) <> 0
          OR COALESCE(RET."Retencion 4", 0) <> 0
          OR COALESCE(RET."Retencion 5", 0) <> 0
          OR COALESCE(RET."Retencion 6", 0) <> 0
        THEN 'SI'
        ELSE 'NO'
    END AS "RETENCION",

    CASE
        WHEN ODPO."DocTotal" - COALESCE(ODPO."PaidToDate", 0) > 0
            AND COALESCE(PAGOS_POSTERIORES."Importe", 0) > 0
        THEN 'PENDIENTE CON PAGOS POSTERIORES AL CORTE'
        WHEN ODPO."DocTotal" - COALESCE(ODPO."PaidToDate", 0) > 0
        THEN 'PENDIENTE DE PAGO'
        ELSE 'PAGADO DESPUES DEL CORTE'
    END AS "ESTADO DE PAGO",

    -- TOTAL ORIGINAL DE RETENCIONES, SIN APLICAR LA PROPORCION
    ROUND(COALESCE(RET."Retencion 1", 0) + COALESCE(RET."Retencion 2", 0)
        + COALESCE(RET."Retencion 3", 0) + COALESCE(RET."Retencion 4", 0)
        + COALESCE(RET."Retencion 5", 0) + COALESCE(RET."Retencion 6", 0), 2) AS "TOTAL RETENCION DOCUMENTO"
FROM ODPO
    -- PAGOS POSTERIORES A LA FECHA DE CORTE
    LEFT JOIN (
        SELECT
            VPM2."DocEntry",
            SUM(VPM2."SumApplied") AS "Importe"
        FROM VPM2
            INNER JOIN OVPM ON OVPM."DocEntry" = VPM2."DocNum"
                AND OVPM."Canceled" = 'N'
        WHERE VPM2."InvType" = '204'
            AND OVPM."DocDate" > '[%1]'
        GROUP BY VPM2."DocEntry"
    ) PAGOS_POSTERIORES ON PAGOS_POSTERIORES."DocEntry" = ODPO."DocEntry"

    LEFT JOIN (
        SELECT
            DPO5."AbsEntry",
            SUM(CASE WHEN DPO5."WTCode" = '2V' THEN DPO5."WTAmnt" ELSE 0 END) AS "Retencion 1",
            SUM(CASE WHEN DPO5."WTCode" = '1I' THEN DPO5."WTAmnt" ELSE 0 END) AS "Retencion 2",
            SUM(CASE WHEN DPO5."WTCode" = '1V' THEN DPO5."WTAmnt" ELSE 0 END) AS "Retencion 3",
            SUM(CASE WHEN DPO5."WTCode" = 'FV' THEN DPO5."WTAmnt" ELSE 0 END) AS "Retencion 4",
            SUM(CASE WHEN DPO5."WTCode" = '4V' THEN DPO5."WTAmnt" ELSE 0 END) AS "Retencion 5",
            SUM(CASE WHEN DPO5."WTCode" = '3V' THEN DPO5."WTAmnt" ELSE 0 END) AS "Retencion 6"
        FROM DPO5
        GROUP BY DPO5."AbsEntry"
    ) RET ON ODPO."DocEntry" = RET."AbsEntry"

    LEFT JOIN OCRD ON OCRD."CardCode" = ODPO."CardCode"

WHERE ODPO."DocDate" BETWEEN '[%0]' AND '[%1]'
    AND ODPO."CANCELED" = 'N'
    AND ODPO."DocTotal" - COALESCE(ODPO."PaidToDate", 0) + COALESCE(PAGOS_POSTERIORES."Importe", 0) > 0

ORDER BY "FECHA FACTURA" DESC;
