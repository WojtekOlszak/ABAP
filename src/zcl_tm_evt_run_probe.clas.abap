CLASS zcl_tm_evt_run_probe DEFINITION PUBLIC FINAL CREATE PUBLIC.
  PUBLIC SECTION.
    INTERFACES if_oo_adt_classrun.
  PRIVATE SECTION.
    TYPES BEGIN OF ty_case_result.
    TYPES case_name TYPE string.
    TYPES passed TYPE abap_bool.
    TYPES create_accepted TYPE abap_bool.
    TYPES simulation_attempted TYPE abap_bool.
    TYPES simulation_accepted TYPE abap_bool.
    TYPES document_link_verified TYPE abap_bool.
    TYPES request_context_verified TYPE abap_bool.
    TYPES distinct_run_ids TYPE abap_bool.
    TYPES persisted_records_found TYPE abap_bool.
    TYPES details TYPE string_table.
    TYPES END OF ty_case_result.

    METHODS run_case
      IMPORTING iv_case_name TYPE string
                iv_origin_user TYPE ztm_evt_user_name
                iv_switch_enabled TYPE abap_bool
                iv_origin_valid TYPE abap_bool
                iv_with_document TYPE abap_bool
      RETURNING VALUE(rs_result) TYPE ty_case_result.

    METHODS run_starter_case
      IMPORTING iv_origin_user TYPE ztm_evt_user_name
                iv_switch_enabled TYPE abap_bool
      RETURNING VALUE(rs_result) TYPE ty_case_result.

    METHODS get_messages
      IMPORTING it_reported TYPE ANY TABLE
      RETURNING VALUE(rt_messages) TYPE string_table.
ENDCLASS.

CLASS zcl_tm_evt_run_probe IMPLEMENTATION.
  METHOD if_oo_adt_classrun~main.
    TRY.
        DATA(runtime_user) = cl_abap_context_info=>get_user_technical_name( ).
        IF runtime_user IS INITIAL OR strlen( runtime_user ) > 12.
          out->write( 'The runtime user is missing or exceeds the supported user name length.' ).
          RETURN.
        ENDIF.
        DATA origin_user TYPE ztm_evt_user_name.
        origin_user = runtime_user.
        out->write( |Runtime user: { runtime_user }; client: { sy-mandt }.| ).
        out->write( data = if_abap_behv=>auth name = 'RAP_AUTH_VALUES' ).

        "Evaluate the exact object/field values used by the existing DCL.
        AUTHORITY-CHECK OBJECT 'S_TABU_NAM'
          ID 'TABLE' FIELD 'ZI_CHECKTABLEFOREVENTR'
          ID 'ACTVT' FIELD '03'.
        DATA(read_authorization_subrc) = sy-subrc.

        AUTHORITY-CHECK OBJECT 'S_TABU_NAM'
          ID 'TABLE' FIELD 'ZI_CHECKTABLEFOREVENTR'
          ID 'ACTVT' FIELD '02'.
        DATA(change_authorization_subrc) = sy-subrc.

        out->write( |READ_AUTH_03_SUBRC: { read_authorization_subrc }.| ).
        out->write( |CHANGE_AUTH_02_SUBRC: { change_authorization_subrc }.| ).

        "Compare current-user switch data with the generated MBC CDS
        "read. CDS access control is respected; no privileged read is used.
        SELECT FROM ztm_evt_user
          FIELDS user_name, auto_events
          WHERE user_name = @runtime_user
          INTO TABLE @DATA(switch_table_rows).
        out->write( data = switch_table_rows name = 'SWITCH_TABLE_CURRENT_USER' ).

        SELECT FROM zi_checktableforeventr
          FIELDS UserName, AutoEvents
          WHERE UserName = @runtime_user
          INTO TABLE @DATA(switch_cds_rows).
        out->write( data = switch_cds_rows name = 'SWITCH_CDS_CURRENT_USER' ).

        DATA(switch_enabled) = zcl_tm_evt_user_access=>is_current_user_enabled( ).
        out->write( |AUTO_EVENTS enabled: { switch_enabled }.| ).
        out->write( 'This probe simulates early save and rolls back every case.' ).

        DATA other_origin TYPE ztm_evt_user_name VALUE 'Z_OTHER_USER'.
        IF other_origin = origin_user.
          other_origin = 'Z_ALT_USER'.
        ENDIF.

        TYPES BEGIN OF ty_case.
        TYPES name TYPE string.
        TYPES origin TYPE ztm_evt_user_name.
        TYPES origin_valid TYPE abap_bool.
        TYPES with_document TYPE abap_bool.
        TYPES END OF ty_case.
        DATA cases TYPE STANDARD TABLE OF ty_case WITH EMPTY KEY.
        cases = VALUE #(
          ( name = 'OWN_RUN' origin = origin_user
            origin_valid = abap_true with_document = abap_false )
          ( name = 'FORGED_ORIGIN' origin = other_origin
            origin_valid = abap_false with_document = abap_false )
          ( name = 'RUN_WITH_DOCUMENT' origin = origin_user
            origin_valid = abap_true with_document = abap_true ) ).

        DATA failed_cases TYPE i.
        LOOP AT cases INTO DATA(test_case).
          DATA(result) = run_case(
            iv_case_name = test_case-name
            iv_origin_user = test_case-origin
            iv_switch_enabled = switch_enabled
            iv_origin_valid = test_case-origin_valid
            iv_with_document = test_case-with_document ).
          out->write( data = result name = test_case-name ).
          IF result-passed = abap_true.
            out->write( |PASS: { test_case-name }.| ).
          ELSE.
            failed_cases = failed_cases + 1.
            out->write( |FAIL: { test_case-name }; inspect DETAILS.| ).
          ENDIF.
        ENDLOOP.
        DATA(starter_result) = run_starter_case(
          iv_origin_user = origin_user
          iv_switch_enabled = switch_enabled ).
        out->write( data = starter_result name = 'RUN_STARTER' ).
        IF starter_result-passed = abap_true.
          out->write( 'PASS: RUN_STARTER.' ).
        ELSE.
          failed_cases = failed_cases + 1.
          out->write( 'FAIL: RUN_STARTER; inspect DETAILS.' ).
        ENDIF.
        out->write( |Probe completed; failed cases: { failed_cases }.| ).
        IF switch_enabled = abap_false.
          out->write( 'Only switch-OFF rejection was tested. Repeat with the current user enabled to test identity validation and document creation.' ).
        ENDIF.
      CATCH cx_root INTO DATA(error).
        ROLLBACK ENTITIES.
        out->write( |Probe aborted: { error->get_text( ) }| ).
    ENDTRY.
  ENDMETHOD.

  METHOD run_case.
    "A synthetic FO UUID and delivery number are persistence fixtures.
    "This class never reads or changes a SAP freight order or delivery.
    CONSTANTS fixture_fo_uuid TYPE ztm_evt_run-freight_order_uuid
      VALUE '00112233445566778899AABBCCDDEEFF'.
    DATA run_uuid TYPE ztm_evt_run-run_uuid.
    rs_result-case_name = iv_case_name.
    ROLLBACK ENTITIES.

    TRY.
        DATA create_failed TYPE RESPONSE FOR FAILED EARLY zi_tm_evt_run.
        DATA create_reported TYPE RESPONSE FOR REPORTED EARLY zi_tm_evt_run.
        DATA mapped TYPE RESPONSE FOR MAPPED EARLY zi_tm_evt_run.
        IF iv_with_document = abap_true.
          MODIFY ENTITIES OF zi_tm_evt_run
            ENTITY Run
            CREATE FIELDS ( FreightOrderUUID OriginUser RequestedAt
                            ProcessingStatus CurrentStep RetryCount )
            WITH VALUE #(
              ( %cid = 'PROBE_RUN'
                FreightOrderUUID = fixture_fo_uuid
                OriginUser = iv_origin_user
                RequestedAt = utclong_current( )
                ProcessingStatus = 'N'
                CurrentStep = 'SOURCE_EVENTS'
                RetryCount = 0 ) )
            ENTITY Run
            CREATE BY \_Documents
            FIELDS ( DocumentRole OutboundDelivery ProcessingStatus )
            WITH VALUE #(
              ( %cid_ref = 'PROBE_RUN'
                %target = VALUE #(
                  ( %cid = 'PROBE_DOCUMENT'
                    DocumentRole = 'I'
                    OutboundDelivery = '0000000001'
                    ProcessingStatus = 'N' ) ) ) )
            MAPPED mapped
            FAILED create_failed
            REPORTED create_reported.
        ELSE.
          MODIFY ENTITIES OF zi_tm_evt_run
            ENTITY Run
            CREATE FIELDS ( FreightOrderUUID OriginUser RequestedAt
                            ProcessingStatus CurrentStep RetryCount )
            WITH VALUE #(
              ( %cid = 'PROBE_RUN'
                FreightOrderUUID = fixture_fo_uuid
                OriginUser = iv_origin_user
                RequestedAt = utclong_current( )
                ProcessingStatus = 'N'
                CurrentStep = 'SOURCE_EVENTS'
                RetryCount = 0 ) )
            MAPPED mapped
            FAILED create_failed
            REPORTED create_reported.
        ENDIF.

        DATA(messages) = get_messages( create_reported-run ).
        APPEND LINES OF messages TO rs_result-details.
        messages = get_messages( create_reported-document ).
        APPEND LINES OF messages TO rs_result-details.
        READ TABLE mapped-run INDEX 1 INTO DATA(mapped_run).
        IF sy-subrc = 0.
          run_uuid = mapped_run-RunUUID.
        ENDIF.
        rs_result-create_accepted = xsdbool(
          create_failed IS INITIAL AND run_uuid IS NOT INITIAL ).

        IF iv_switch_enabled = abap_false.
          rs_result-passed = xsdbool(
            create_failed-run IS NOT INITIAL
            AND mapped-run IS INITIAL AND mapped-document IS INITIAL ).
          APPEND 'Expected switch-OFF outcome: create is rejected before save.' TO rs_result-details.
        ELSEIF rs_result-create_accepted = abap_false.
          APPEND 'Create was unexpectedly rejected for an enabled user; inspect the RAP messages.' TO rs_result-details.
        ELSE.
          IF iv_with_document = abap_true.
            READ TABLE mapped-document INDEX 1 INTO DATA(mapped_document).
            IF sy-subrc = 0 AND mapped_document-DocumentUUID IS NOT INITIAL.
              READ ENTITIES OF zi_tm_evt_run
                ENTITY Document
                FIELDS ( RunUUID )
                WITH VALUE #( ( DocumentUUID = mapped_document-DocumentUUID ) )
                RESULT DATA(documents)
                FAILED DATA(document_read_failed)
                REPORTED DATA(document_read_reported).
              messages = get_messages( document_read_reported-document ).
              APPEND LINES OF messages TO rs_result-details.
              READ TABLE documents INDEX 1 INTO DATA(document).
              IF sy-subrc = 0 AND document_read_failed IS INITIAL
                 AND document-RunUUID = run_uuid.
                rs_result-document_link_verified = abap_true.
              ENDIF.
            ENDIF.
          ENDIF.

          rs_result-simulation_attempted = abap_true.
          COMMIT ENTITIES IN SIMULATION MODE
            RESPONSE OF zi_tm_evt_run
            FAILED DATA(save_failed)
            REPORTED DATA(save_reported).
          DATA(save_subrc) = sy-subrc.
          rs_result-simulation_accepted = xsdbool(
            save_subrc = 0 AND save_failed IS INITIAL ).
          messages = get_messages( save_reported-run ).
          APPEND LINES OF messages TO rs_result-details.
          messages = get_messages( save_reported-document ).
          APPEND LINES OF messages TO rs_result-details.

          IF iv_origin_valid = abap_true.
            rs_result-passed = xsdbool(
              rs_result-simulation_accepted = abap_true
              AND ( iv_with_document = abap_false
                    OR rs_result-document_link_verified = abap_true ) ).
          ELSE.
            DATA(identity_message_found) = abap_false.
            LOOP AT rs_result-details INTO DATA(detail).
              IF detail CS 'OriginUser must match the verified runtime user'.
                identity_message_found = abap_true.
              ENDIF.
            ENDLOOP.
            rs_result-passed = xsdbool(
              rs_result-simulation_accepted = abap_false
              AND save_failed-run IS NOT INITIAL
              AND identity_message_found = abap_true ).
          ENDIF.
          APPEND |Early-save simulation returned SY-SUBRC={ save_subrc }.| TO rs_result-details.
        ENDIF.
      CATCH cx_root INTO DATA(error).
        rs_result-passed = abap_false.
        APPEND |Probe case failed: { error->get_text( ) }| TO rs_result-details.
    ENDTRY.

    "Simulation processes early save only. Rollback also clears buffers
    "and locks after successful or rejected simulations.
    ROLLBACK ENTITIES.
    IF run_uuid IS NOT INITIAL.
      SELECT SINGLE run_uuid FROM ztm_evt_run
        WHERE run_uuid = @run_uuid INTO @DATA(persisted_run).
      IF sy-subrc = 0.
        rs_result-persisted_records_found = abap_true.
      ENDIF.
      SELECT SINGLE document_uuid FROM ztm_evt_doc
        WHERE run_uuid = @run_uuid INTO @DATA(persisted_document).
      IF sy-subrc = 0.
        rs_result-persisted_records_found = abap_true.
      ENDIF.
    ENDIF.
    IF rs_result-persisted_records_found = abap_true.
      rs_result-passed = abap_false.
      APPEND 'Unexpected persistent probe records were found; inspect the persistence before continuing.' TO rs_result-details.
    ELSE.
      APPEND 'No persistent records were found for this probe run.' TO rs_result-details.
    ENDIF.
  ENDMETHOD.

  METHOD run_starter_case.
    CONSTANTS fixture_fo_uuid TYPE ztm_evt_run-freight_order_uuid
      VALUE '00112233445566778899AABBCCDDEEFF'.
    DATA run_uuid TYPE ztm_evt_run-run_uuid.
    DATA second_run_uuid TYPE ztm_evt_run-run_uuid.
    rs_result-case_name = 'RUN_STARTER'.
    ROLLBACK ENTITIES.

    TRY.
        DATA(request_start) = utclong_current( ).
        run_uuid = zcl_tm_evt_run_starter=>create_for_current_user(
          iv_freight_order_uuid = fixture_fo_uuid ).
        rs_result-create_accepted = xsdbool( run_uuid IS NOT INITIAL ).

        IF iv_switch_enabled = abap_false.
          rs_result-passed = abap_false.
          APPEND 'The run starter unexpectedly accepted a request with the switch OFF.' TO rs_result-details.
        ELSE.
          "Verify multiple requests in the same RAP transaction. The
          "starter allocates runs; trigger deduplication belongs to the
          "later Ready integration, not to this synthetic probe.
          second_run_uuid = zcl_tm_evt_run_starter=>create_for_current_user(
            iv_freight_order_uuid = fixture_fo_uuid ).
          DATA(request_end) = utclong_current( ).
          rs_result-distinct_run_ids = xsdbool(
            run_uuid IS NOT INITIAL AND second_run_uuid IS NOT INITIAL
            AND run_uuid <> second_run_uuid ).

          READ ENTITIES OF zi_tm_evt_run
            ENTITY Run
            FIELDS ( FreightOrderUUID OriginUser RequestedAt SourceEventAt
                     DestinationEventAt ProcessingStatus CurrentStep RetryCount )
            WITH VALUE #( ( RunUUID = run_uuid )
                          ( RunUUID = second_run_uuid ) )
            RESULT DATA(runs)
            FAILED DATA(read_failed)
            REPORTED DATA(read_reported).
          DATA(messages) = get_messages( read_reported-run ).
          APPEND LINES OF messages TO rs_result-details.
          rs_result-request_context_verified = xsdbool(
            read_failed IS INITIAL AND lines( runs ) = 2
            AND rs_result-distinct_run_ids = abap_true ).
          LOOP AT runs INTO DATA(run).
            IF ( run-RunUUID <> run_uuid AND run-RunUUID <> second_run_uuid )
               OR run-FreightOrderUUID <> fixture_fo_uuid
               OR run-OriginUser <> iv_origin_user
               OR run-RequestedAt < request_start
               OR run-RequestedAt > request_end
               OR run-SourceEventAt IS NOT INITIAL
               OR run-DestinationEventAt IS NOT INITIAL
               OR run-ProcessingStatus <> zcl_tm_evt_run_starter=>co_status_new
               OR run-CurrentStep <> zcl_tm_evt_run_starter=>co_step_source_events
               OR run-RetryCount <> 0.
              rs_result-request_context_verified = abap_false.
            ENDIF.
          ENDLOOP.
          IF rs_result-request_context_verified = abap_true.
            APPEND 'Verified server-derived origin, request time, initial state, and distinct RunUUIDs for two requests.' TO rs_result-details.
          ELSE.
            APPEND 'Run request context or UUID mapping did not match the expected server-derived values; inspect the run read results.' TO rs_result-details.
          ENDIF.

          rs_result-simulation_attempted = abap_true.
          COMMIT ENTITIES IN SIMULATION MODE
            RESPONSE OF zi_tm_evt_run
            FAILED DATA(save_failed)
            REPORTED DATA(save_reported).
          DATA(save_subrc) = sy-subrc.
          rs_result-simulation_accepted = xsdbool(
            save_subrc = 0 AND save_failed IS INITIAL ).
          messages = get_messages( save_reported-run ).
          APPEND LINES OF messages TO rs_result-details.
          messages = get_messages( save_reported-document ).
          APPEND LINES OF messages TO rs_result-details.
          rs_result-passed = xsdbool(
            rs_result-create_accepted = abap_true
            AND rs_result-request_context_verified = abap_true
            AND rs_result-simulation_accepted = abap_true ).
          APPEND |Early-save simulation returned SY-SUBRC={ save_subrc }.| TO rs_result-details.
        ENDIF.
      CATCH zcx_tm_fo_local_evt INTO DATA(starter_error).
        DATA(starter_detail) = starter_error->get_text( ).
        rs_result-passed = xsdbool(
          iv_switch_enabled = abap_false AND run_uuid IS INITIAL
          AND starter_detail CS 'Automatic TM processing is disabled' ).
        APPEND starter_detail TO rs_result-details.
        IF rs_result-passed = abap_true.
          APPEND 'Expected switch-OFF outcome: the run starter rejected the request before create.' TO rs_result-details.
        ENDIF.
      CATCH cx_root INTO DATA(error).
        rs_result-passed = abap_false.
        APPEND |Run starter probe failed: { error->get_text( ) }| TO rs_result-details.
    ENDTRY.

    ROLLBACK ENTITIES.
    DATA run_ids TYPE STANDARD TABLE OF ztm_evt_run-run_uuid WITH EMPTY KEY.
    APPEND run_uuid TO run_ids.
    APPEND second_run_uuid TO run_ids.
    LOOP AT run_ids INTO DATA(check_uuid).
      CHECK check_uuid IS NOT INITIAL.
      SELECT SINGLE run_uuid FROM ztm_evt_run
        WHERE run_uuid = @check_uuid INTO @DATA(persisted_run).
      IF sy-subrc = 0.
        rs_result-persisted_records_found = abap_true.
      ENDIF.
      SELECT SINGLE document_uuid FROM ztm_evt_doc
        WHERE run_uuid = @check_uuid INTO @DATA(persisted_document).
      IF sy-subrc = 0.
        rs_result-persisted_records_found = abap_true.
      ENDIF.
    ENDLOOP.
    IF rs_result-persisted_records_found = abap_true.
      rs_result-passed = abap_false.
      APPEND 'Unexpected persistent probe records were found; inspect the persistence before continuing.' TO rs_result-details.
    ELSE.
      APPEND 'No persistent records were found for either run starter request.' TO rs_result-details.
    ENDIF.
  ENDMETHOD.

  METHOD get_messages.
    FIELD-SYMBOLS <message> TYPE REF TO if_abap_behv_message.
    LOOP AT it_reported ASSIGNING FIELD-SYMBOL(<entry>).
      ASSIGN COMPONENT '%MSG' OF STRUCTURE <entry> TO <message>.
      IF sy-subrc = 0 AND <message> IS BOUND.
        APPEND <message>->if_message~get_text( ) TO rt_messages.
      ENDIF.
    ENDLOOP.
  ENDMETHOD.
ENDCLASS.

