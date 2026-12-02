@EndUserText.label: 'Check Table for Event Reporting Singleto'
@AccessControl.authorizationCheck: #NOT_REQUIRED
@Semantics.valueRange.maximum: '1'
@ObjectModel.semanticKey: [ 'SingletonID' ]
@UI: {
  headerInfo: {
    typeName: 'CheckTableForEveAll'
  }
}
define root view entity ZI_CheckTableForEventR_S
  as select from I_Language
    left outer join ZTM_EVT_USER on 0 = 0
  composition [0..*] of ZI_CheckTableForEventR as _CheckTableForEventR
{
  @UI.facet: [ {
    id: 'CheckTableForEventR', 
    purpose: #STANDARD, 
    type: #LINEITEM_REFERENCE, 
    label: 'Check Table for Event Reporting', 
    position: 1 , 
    targetElement: '_CheckTableForEventR'
  } ]
  @UI.lineItem: [ {
    position: 1 
  } ]
  key 1 as SingletonID,
  _CheckTableForEventR,
  @UI.hidden: true
  max( ZTM_EVT_USER.LAST_CHANGED_AT ) as LastChangedAtMax
}
where I_Language.Language = $session.system_language
