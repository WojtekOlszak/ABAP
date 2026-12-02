"Paste this source into Local Types / CCIMP of ZBP_I_TM_EVT_RUN.
CLASS lhc_run DEFINITION INHERITING FROM cl_abap_behavior_handler.
  PRIVATE SECTION.
    TYPES BEGIN OF ty_access.
    TYPES user_name TYPE ztm_evt_user_name.
    TYPES enabled TYPE abap_bool.
    TYPES detail TYPE string.
    TYPES END OF ty_access.

    METHODS get_global_authorizations FOR GLOBAL AUTHORIZATION
      IMPORTING REQUEST requested_authorizations FOR Run
      RESULT result.

    METHODS get_instance_authorizations FOR INSTANCE AUTHORIZATION
      IMPORTING keys REQUEST requested_authorizations FOR Run
      RESULT result.

    METHODS validate_run_identity FOR VALIDATE ON SAVE
      IMPORTING keys FOR Run~ValidateRunIdentity.

    METHODS get_current_access
      RETURNING VALUE(rs_access) TYPE ty_access.
ENDCLASS.

CLASS lhc_run IMPLEMENTATION.
  METHOD get_global_authorizations.
    DATA(access) = get_current_access( ).
    DATA(permission) = if_abap_behv=>auth-unauthorized.
    IF access-enabled = abap_true.
      permission = if_abap_behv=>auth-allowed.
    ELSE.
      APPEND VALUE #(
        %msg = new_message_with_text(
          severity = if_abap_behv_message=>severity-error
          text = access-detail ) ) TO reported-run.
    ENDIF.
    result = VALUE #(
      %create = permission
      %update = permission ).
  ENDMETHOD.

  METHOD get_instance_authorizations.
    DATA(access) = get_current_access( ).
    "Local mode is used only for our own persistence BO, inside its
    "authorization handler. It is not used against SAP business objects.
    READ ENTITIES OF zi_tm_evt_run IN LOCAL MODE
      ENTITY Run
      FIELDS ( OriginUser )
      WITH CORRESPONDING #( keys )
      RESULT DATA(runs)
      FAILED DATA(read_failed)
      REPORTED DATA(read_reported).

    LOOP AT keys INTO DATA(key).
      DATA(permission) = if_abap_behv=>auth-unauthorized.
      DATA detail TYPE string.
      CLEAR detail.
      READ TABLE runs INTO DATA(run)
        WITH TABLE KEY id COMPONENTS RunUUID = key-RunUUID.
      IF access-enabled <> abap_true.
        detail = access-detail.
      ELSEIF sy-subrc <> 0.
        detail = 'The processing run could not be read; update authorization was denied.'.
      ELSEIF run-OriginUser IS INITIAL
          OR run-OriginUser <> access-user_name.
        detail = 'Only the originating user may modify this processing run.'.
      ELSE.
        permission = if_abap_behv=>auth-allowed.
      ENDIF.

      APPEND VALUE #(
        %tky = key-%tky
        %update = permission ) TO result.
      IF detail IS NOT INITIAL.
        APPEND VALUE #(
          %tky = key-%tky
          %msg = new_message_with_text(
            severity = if_abap_behv_message=>severity-error
            text = detail ) ) TO reported-run.
      ENDIF.
    ENDLOOP.
  ENDMETHOD.

  METHOD validate_run_identity.
    "Creation has global authorization only. Validate the supplied
    "origin against the verified runtime user before the managed save.
    DATA(access) = get_current_access( ).
    READ ENTITIES OF zi_tm_evt_run IN LOCAL MODE
      ENTITY Run
      FIELDS ( OriginUser FreightOrderUUID RequestedAt )
      WITH CORRESPONDING #( keys )
      RESULT DATA(runs)
      FAILED DATA(read_failed)
      REPORTED DATA(read_reported).

    LOOP AT keys INTO DATA(key).
      DATA detail TYPE string.
      CLEAR detail.
      READ TABLE runs INTO DATA(run)
        WITH TABLE KEY id COMPONENTS RunUUID = key-RunUUID.
      IF access-enabled <> abap_true.
        detail = access-detail.
      ELSEIF sy-subrc <> 0.
        detail = 'The processing run could not be read; identity validation failed.'.
      ELSEIF run-OriginUser IS INITIAL
          OR run-OriginUser <> access-user_name.
        detail = 'OriginUser must match the verified runtime user; the processing run was not saved.'.
      ELSEIF run-FreightOrderUUID IS INITIAL.
        detail = 'FreightOrderUUID is required; the processing run was not saved.'.
      ELSEIF run-RequestedAt IS INITIAL.
        detail = 'RequestedAt is required; the processing run was not saved.'.
      ENDIF.

      IF detail IS NOT INITIAL.
        APPEND VALUE #( %tky = key-%tky ) TO failed-run.
        APPEND VALUE #(
          %tky = key-%tky
          %msg = new_message_with_text(
            severity = if_abap_behv_message=>severity-error
            text = detail ) ) TO reported-run.
      ENDIF.
    ENDLOOP.
  ENDMETHOD.

  METHOD get_current_access.
    rs_access-enabled = abap_false.
    TRY.
        DATA(runtime_user) = cl_abap_context_info=>get_user_technical_name( ).
        IF runtime_user IS INITIAL OR strlen( runtime_user ) > 12.
          rs_access-detail = 'The runtime user is missing or exceeds the supported technical user name length.'.
          RETURN.
        ENDIF.
        rs_access-user_name = runtime_user.
        rs_access-enabled = zcl_tm_evt_user_access=>is_current_user_enabled( ).
        IF rs_access-enabled <> abap_true.
          rs_access-detail = |Automatic TM processing is disabled for user { runtime_user }.|.
        ENDIF.
      CATCH cx_root INTO DATA(error).
        "A RAP behavior handler returns authorization/validation
        "messages; it must not propagate an event-handler exception.
        rs_access-enabled = abap_false.
        rs_access-detail = |User switch check failed: { error->get_text( ) }|.
    ENDTRY.
  ENDMETHOD.
ENDCLASS.

CLASS lsc_tm_evt_run DEFINITION INHERITING FROM cl_abap_behavior_saver.
  PROTECTED SECTION.
    METHODS save_modified REDEFINITION.
ENDCLASS.

CLASS lsc_tm_evt_run IMPLEMENTATION.
  METHOD save_modified.
    "Managed RAP persists the run. Publish only new source-phase requests.
    "Updates and document creation do not publish another start event.
    DATA requested_runs TYPE TABLE FOR EVENT zi_tm_evt_run~ProcessingRequested.
    LOOP AT create-run INTO DATA(created_run).
      CHECK created_run-ProcessingStatus = 'N'
        AND created_run-CurrentStep = 'SOURCE_EVENTS'.
      APPEND VALUE #(
        %key = VALUE #( RunUUID = created_run-RunUUID ) ) TO requested_runs.
    ENDLOOP.

    IF requested_runs IS NOT INITIAL.
      RAISE ENTITY EVENT ZI_TM_EVT_RUN~ProcessingRequested FROM requested_runs.
    ENDIF.
  ENDMETHOD.
ENDCLASS.

