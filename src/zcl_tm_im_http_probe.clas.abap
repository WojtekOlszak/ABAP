CLASS zcl_tm_im_http_probe DEFINITION PUBLIC FINAL CREATE PUBLIC.
  PUBLIC SECTION.
    INTERFACES if_oo_adt_classrun.
  PRIVATE SECTION.
    TYPES BEGIN OF ty_api_message.
    TYPES lang TYPE string.
    TYPES value TYPE string.
    TYPES END OF ty_api_message.
    TYPES BEGIN OF ty_api_error.
    TYPES code TYPE string.
    TYPES message TYPE ty_api_message.
    TYPES END OF ty_api_error.
    TYPES BEGIN OF ty_api_error_response.
    TYPES error TYPE ty_api_error.
    TYPES END OF ty_api_error_response.
ENDCLASS.

CLASS zcl_tm_im_http_probe IMPLEMENTATION.
  METHOD if_oo_adt_classrun~main.
    CONSTANTS delivery_document TYPE string VALUE '0080000050'.
    DATA client TYPE REF TO if_web_http_client.
    DATA stage TYPE string VALUE 'Communication arrangement destination'.

    out->write( |Runtime user: { cl_abap_context_info=>get_user_technical_name( ) }; client: { sy-mandt }; delivery: { delivery_document }.| ).
    IF sy-mandt <> '100'.
      out->write( 'Run this connection probe in client 100, where the communication arrangement was configured.' ).
      RETURN.
    ENDIF.

    TRY.
        DATA(destination) = cl_http_destination_provider=>create_by_comm_arrangement(
          comm_scenario = 'ZTM_GI_HTTP'
          service_id = 'ZTM_GI_IM_REST'
          comm_system_id = 'ZTM_SELF' ).
        client = cl_web_http_client_manager=>create_by_http_destination( destination ).
        client->accept_cookies( i_allow = abap_true ).

        DATA(delivery_id) = zcl_tm_im_pgi_http=>normalize_delivery_id( delivery_document ).
        DATA(entity_path) = zcl_tm_im_pgi_http=>build_entity_path( delivery_id ).
        "Use the confirmed version spelling with either installed adapter version.
        REPLACE FIRST OCCURRENCE OF ';v=2/' IN entity_path WITH ';v=0002/'.
        "The communication arrangement already supplies the service root.
        REPLACE FIRST OCCURRENCE OF '/sap/opu/odata/sap/API_OUTBOUND_DELIVERY_SRV;v=0002/'
          IN entity_path WITH ''.
        DATA(request) = client->get_http_request( ).
        request->set_uri_path( i_uri_path = entity_path ).
        request->set_query( query = '$select=DeliveryDocument,OverallGoodsMovementStatus,OverallPickingStatus' ).
        request->set_header_field( i_name = 'Accept' i_value = 'application/json' ).
        request->set_header_field( i_name = 'X-CSRF-Token' i_value = 'Fetch' ).
        out->write( |GET path: { entity_path }.| ).

        stage = 'HTTP delivery GET'.
        DATA(response) = client->execute(
          i_method = if_web_http_client=>get i_timeout = 30 ).
        DATA(http_status) = response->get_status( ).
        out->write( |HTTP_GET_STATUS: { http_status-code }; reason: { http_status-reason }.| ).
        DATA(request_uri) = request->get_header_field( i_name = '~request_uri' ).
        out->write( |HTTP_REQUEST_URI: { request_uri }.| ).
        IF http_status-code <> 200.
          DATA(content_type) = response->get_header_field( i_name = 'Content-Type' ).
          out->write( |HTTP_CONTENT_TYPE: { content_type }.| ).
          DATA(error_body) = response->get_text( ).
          IF content_type CS 'json'.
            TRY.
                DATA api_error_response TYPE ty_api_error_response.
                DATA(api_error_mapping) = xco_cp_json=>transformation->name_replacement(
                  VALUE #( ( old_name = 'error' new_name = 'ERROR' )
                           ( old_name = 'code' new_name = 'CODE' )
                           ( old_name = 'message' new_name = 'MESSAGE' )
                           ( old_name = 'lang' new_name = 'LANG' )
                           ( old_name = 'value' new_name = 'VALUE' ) ) ).
                xco_cp_json=>data->from_string( error_body )->apply(
                  VALUE #( ( api_error_mapping ) ) )->write_to( REF #( api_error_response ) ).
                out->write( |API_ERROR_CODE: { api_error_response-error-code }.| ).
                out->write( |API_ERROR_MESSAGE: { api_error_response-error-message-value }| ).
              CATCH cx_root.
                out->write( 'The response JSON could not be decoded as an OData V2 error.' ).
            ENDTRY.
          ELSEIF http_status-code = 404.
            IF content_type CS 'xml'.
              IF strlen( error_body ) > 3000.
                error_body = substring( val = error_body len = 3000 ).
              ENDIF.
              out->write( |HTTP_ERROR_BODY: { error_body }| ).
            ELSE.
              FIND PCRE '<title[^>]*>([^<]*)</title>' IN error_body
                IGNORING CASE SUBMATCHES DATA(error_title).
              IF sy-subrc = 0.
                out->write( |HTTP_ERROR_TITLE: { error_title }.| ).
              ELSE.
                out->write( 'No structured API error or HTML title was returned.' ).
              ENDIF.
            ENDIF.
          ENDIF.
          RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
            iv_detail = |Expected HTTP 200; received { http_status-code }. Inspect the request URI and API error details before changing configuration.| ).
        ENDIF.

        stage = 'Delivery header JSON decode'.
        DATA(header) = zcl_tm_im_pgi_http=>decode_header( response->get_text( ) ).
        out->write( |HTTP_DELIVERY: { header-delivery_document }; PICKING_STATUS: { header-overall_picking_status }; GI_STATUS: { header-overall_goods_movement_status }.| ).
        IF header-delivery_document <> delivery_id.
          RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
            iv_detail = 'The API response returned another delivery; verify the target system and service configuration.' ).
        ENDIF.

        stage = 'Local committed GI status read'.
        DATA(local_gi_status) = zcl_tm_im_pgi_http=>read_gi_status( delivery_id ).
        out->write( |LOCAL_GI_STATUS: { local_gi_status }.| ).
        IF local_gi_status <> header-overall_goods_movement_status.
          RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
            iv_detail = 'HTTP and local GI states differ; verify the target client and any concurrent delivery changes.' ).
        ENDIF.

        stage = 'ETag and CSRF response header check'.
        DATA(etag) = response->get_header_field( i_name = 'ETag' ).
        IF etag IS INITIAL.
          etag = header-meta_data-etag.
        ENDIF.
        DATA(csrf_token) = response->get_header_field( i_name = 'X-CSRF-Token' ).
        DATA(etag_available) = xsdbool( etag IS NOT INITIAL ).
        DATA(csrf_available) = xsdbool( csrf_token IS NOT INITIAL
          AND csrf_token <> 'Required' AND csrf_token <> 'Fetch' ).
        out->write( |ETAG_AVAILABLE: { etag_available }; CSRF_TOKEN_AVAILABLE: { csrf_available }.| ).
        IF etag_available <> abap_true OR csrf_available <> abap_true.
          RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
            iv_detail = 'The GET succeeded, but ETag or CSRF token is missing; the API connection prerequisites are incomplete.' ).
        ENDIF.
        out->write( 'PASS: IM_API_GET. Delivery identity, GI state, ETag and CSRF token were verified.' ).
      CATCH cx_root INTO DATA(error).
        out->write( |FAIL: IM_API_GET. { stage }: { error->get_text( ) }| ).
    ENDTRY.

    IF client IS BOUND.
      TRY.
          client->close( ).
        CATCH cx_web_http_client_error INTO DATA(close_error).
          out->write( |HTTP client close failed: { close_error->get_text( ) }| ).
      ENDTRY.
    ENDIF.
    out->write( 'Read-only API connection probe completed. No goods issue or event operation was called.' ).
  ENDMETHOD.
ENDCLASS.

