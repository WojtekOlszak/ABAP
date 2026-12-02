@EndUserText.label: 'TM goods issue processing documents'
@AccessControl.authorizationCheck: #NOT_REQUIRED
define view entity ZI_TM_EVT_DOC
  as select from ztm_evt_doc
  association to parent ZI_TM_EVT_RUN as _Run
    on $projection.RunUUID = _Run.RunUUID
{
  key document_uuid       as DocumentUUID,
      run_uuid            as RunUUID,
      document_role       as DocumentRole,
      warehouse_doc_uuid  as WarehouseDocUUID,
      outbound_delivery   as OutboundDelivery,
      warehouse_order     as WarehouseOrder,
      warehouse           as Warehouse,
      processing_status   as ProcessingStatus,
      gi_status           as GIStatus,
      picking_status      as PickingStatus,
      attempt_count       as AttemptCount,
      last_attempt_at     as LastAttemptAt,
      last_checked_at     as LastCheckedAt,
      last_http_status    as LastHTTPStatus,

      @Semantics.user.createdBy: true
      created_by          as CreatedBy,

      @Semantics.systemDateTime.createdAt: true
      created_at          as CreatedAt,

      @Semantics.user.lastChangedBy: true
      last_changed_by     as LastChangedBy,

      @Semantics.systemDateTime.lastChangedAt: true
      last_changed_at     as LastChangedAt,

      @Semantics.systemDateTime.localInstanceLastChangedAt: true
      local_last_changed_at as LocalLastChangedAt,

      _Run
}
