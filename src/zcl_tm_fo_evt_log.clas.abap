CLASS zcl_tm_fo_evt_log DEFINITION PUBLIC FINAL CREATE PRIVATE.
  PUBLIC SECTION.
    CLASS-METHODS write_success
      IMPORTING iv_order_id TYPE string
                iv_order_uuid TYPE string
                iv_run_time TYPE utclong
                iv_text TYPE string
                iv_changed TYPE abap_bool
      RAISING cx_bali_runtime.

    CLASS-METHODS write_failure
      IMPORTING iv_order_id TYPE string
                iv_order_uuid TYPE string
                iv_run_time TYPE utclong
                iv_text TYPE string
      RAISING cx_bali_runtime.

  PRIVATE SECTION.
    TYPES ty_severity TYPE c LENGTH 1.

    CLASS-METHODS create_log
      IMPORTING iv_order_id TYPE string
                iv_order_uuid TYPE string
                iv_run_time TYPE utclong
      RETURNING VALUE(ro_log) TYPE REF TO if_bali_log
      RAISING cx_bali_runtime.

    CLASS-METHODS add_text
      IMPORTING io_log TYPE REF TO if_bali_log
                iv_text TYPE string
                iv_severity TYPE ty_severity
      RAISING cx_bali_runtime.
ENDCLASS.

CLASS zcl_tm_fo_evt_log IMPLEMENTATION.
  METHOD create_log.
    "Create ZTM_FO_EVT / ZREADY_EVENTS in ADT before activating the consumer.
    "A new log handle identifies this order's processing attempt.
    DATA(external_id) = COND string(
      WHEN iv_order_id IS NOT INITIAL THEN iv_order_id
      ELSE iv_order_uuid ).
    ro_log = cl_bali_log=>create_with_header(
      header = cl_bali_header_setter=>create(
        object = 'ZTM_FO_EVT'
        subobject = 'ZREADY_EVENTS'
        external_id = CONV #( external_id ) ) ).

    add_text(
      io_log = ro_log
      iv_text = |Freight order: { external_id }; UUID: { iv_order_uuid }|
      iv_severity = if_bali_constants=>c_severity_information ).
    add_text(
      io_log = ro_log
      iv_text = |Processing run: { iv_run_time } UTC; Runtime user: { cl_abap_context_info=>get_user_technical_name( ) }|
      iv_severity = if_bali_constants=>c_severity_information ).
  ENDMETHOD.

  METHOD add_text.
    "BALI free-text items hold at most 200 characters. Preserve long
    "exception texts as consecutive items instead of truncating them.
    DATA(offset) = 0.
    DATA(text_length) = strlen( iv_text ).
    WHILE offset < text_length.
      DATA(chunk_length) = nmin( val1 = 200 val2 = text_length - offset ).
      DATA(chunk) = substring( val = iv_text off = offset len = chunk_length ).
      io_log->add_item( item = cl_bali_free_text_setter=>create(
        severity = iv_severity
        text = CONV #( chunk ) ) ).
      offset = offset + chunk_length.
    ENDWHILE.
  ENDMETHOD.

  METHOD write_success.
    DATA(log) = create_log(
      iv_order_id = iv_order_id
      iv_order_uuid = iv_order_uuid
      iv_run_time = iv_run_time ).
    DATA(severity) = COND ty_severity(
      WHEN iv_changed = abap_true THEN if_bali_constants=>c_severity_status
      ELSE if_bali_constants=>c_severity_information ).
    add_text( io_log = log iv_text = iv_text iv_severity = severity ).

    "Only call after CL_ABAP_TX=>SAVE. The event framework commits this
    "log together with the business changes on the default connection.
    "No success log survives a rollback of the consumer transaction.
    cl_bali_log_db=>get_instance( )->save_log( log = log ).
  ENDMETHOD.

  METHOD write_failure.
    "Use a fresh log: an earlier success log may still be in the main
    "transaction's uncommitted buffer and must never become durable.
    DATA(log) = create_log(
      iv_order_id = iv_order_id
      iv_order_uuid = iv_order_uuid
      iv_run_time = iv_run_time ).
    add_text(
      io_log = log iv_text = iv_text
      iv_severity = if_bali_constants=>c_severity_error ).

    "SAP's API commits only its service connection. The original
    "consumer exception is still raised; business changes roll back.
    cl_bali_log_db=>get_instance( )->save_log_2nd_db_connection( log = log ).
  ENDMETHOD.
ENDCLASS.

