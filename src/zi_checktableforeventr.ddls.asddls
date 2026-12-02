@EndUserText.label: 'Check Table for Event Reporting'
@AccessControl.authorizationCheck: #MANDATORY
@Metadata.allowExtensions: true
define view entity ZI_CheckTableForEventR
  as select from ZTM_EVT_USER
  association to parent ZI_CheckTableForEventR_S as _CheckTableForEveAll on $projection.SingletonID = _CheckTableForEveAll.SingletonID
{
  key USER_NAME as UserName,
  AUTO_EVENTS as AutoEvents,
  CHANGED_BY as ChangedBy,
  CHANGED_AT as ChangedAt,
  @Semantics.systemDateTime.lastChangedAt: true
  LAST_CHANGED_AT as LastChangedAt,
  @Semantics.systemDateTime.localInstanceLastChangedAt: true
  @Consumption.hidden: true
  LOCAL_LAST_CHANGED_AT as LocalLastChangedAt,
  @Consumption.hidden: true
  1 as SingletonID,
  _CheckTableForEveAll
}
