CLASS zcl_tm_evt_user_access DEFINITION PUBLIC FINAL CREATE PRIVATE.
  PUBLIC SECTION.
    "Only set TRUE after the A/B test documented in USER_ACTIVATION.md.
    "The supplied code does not assume that an asynchronous runtime user
    "is automatically identical to the user who saved Ready.
    CONSTANTS runtime_user_is_trigger_user TYPE abap_bool VALUE abap_true.

    CLASS-METHODS is_current_user_enabled
      RETURNING VALUE(rv_enabled) TYPE abap_bool
      RAISING zcx_tm_fo_local_evt.
ENDCLASS.

CLASS zcl_tm_evt_user_access IMPLEMENTATION.
  METHOD is_current_user_enabled.
    DATA(runtime_user) = cl_abap_context_info=>get_user_technical_name( ).

    IF runtime_user_is_trigger_user = abap_false.
      "Diagnostic only: the caller has not executed ReportEvent yet.
      "This exception intentionally aborts the consumer transaction.
      RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
        iv_detail = |User-context diagnostic: runtime user={ runtime_user }. |
                 && |No checkout/departure executed. Verify origin-user binding before enabling the switch.| ).
    ENDIF.

    rv_enabled = abap_false.
    IF runtime_user IS INITIAL.
      RETURN.
    ENDIF.
    SELECT SINGLE auto_events FROM ztm_evt_user
      WHERE user_name = @runtime_user
      INTO @DATA(enabled).
    IF sy-subrc = 0 AND enabled = abap_true.
      rv_enabled = abap_true.
    ENDIF.
  ENDMETHOD.
ENDCLASS.
