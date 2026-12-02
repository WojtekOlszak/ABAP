@EndUserText.label: 'TM automatic event processing run'
@AccessControl.authorizationCheck: #NOT_REQUIRED
define root view entity ZI_TM_EVT_RUN
  as select from ztm_evt_run
  composition [0..*] of ZI_TM_EVT_DOC as _Documents  
{
  key run_uuid             as RunUUID,
      freight_order_uuid   as FreightOrderUUID,
      origin_user          as OriginUser,
      requested_at         as RequestedAt,
      source_event_at      as SourceEventAt,
      destination_event_at as DestinationEventAt,
      processing_status    as ProcessingStatus,
      current_step         as CurrentStep,
      retry_count          as RetryCount,

      @Semantics.user.createdBy: true
      created_by           as CreatedBy,

      @Semantics.systemDateTime.createdAt: true
      created_at           as CreatedAt,

      @Semantics.user.lastChangedBy: true
      last_changed_by      as LastChangedBy,

      @Semantics.systemDateTime.lastChangedAt: true
      last_changed_at      as LastChangedAt,

      @Semantics.systemDateTime.localInstanceLastChangedAt: true
      local_last_changed_at as LocalLastChangedAt,
      _Documents
}
