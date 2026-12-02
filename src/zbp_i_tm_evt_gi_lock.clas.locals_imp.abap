"Paste into Local Types of ZBP_I_TM_EVT_GI_LOCK.
CLASS lhc_postingguard DEFINITION INHERITING FROM cl_abap_behavior_handler.
  PRIVATE SECTION.
    METHODS get_global_authorizations FOR GLOBAL AUTHORIZATION
      IMPORTING REQUEST requested_authorizations FOR PostingGuard
      RESULT result.
ENDCLASS.

CLASS lhc_postingguard IMPLEMENTATION.
  METHOD get_global_authorizations.
    result = VALUE #(
      %create = if_abap_behv=>auth-unauthorized
      %update = if_abap_behv=>auth-unauthorized ).
    IF requested_authorizations-%create = if_abap_behv=>mk-on
       OR requested_authorizations-%update = if_abap_behv=>mk-on.
      APPEND VALUE #(
        %msg = new_message_with_text(
          severity = if_abap_behv_message=>severity-error
          text = 'Posting guard changes are disabled until the claim authorization and validation are implemented.' ) )
        TO reported-postingguard.
    ENDIF.
  ENDMETHOD.
ENDCLASS.

