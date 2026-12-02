CLASS zcl_tm_dlv_route_probe DEFINITION PUBLIC FINAL CREATE PUBLIC.
  PUBLIC SECTION.
    INTERFACES if_oo_adt_classrun.
ENDCLASS.

CLASS zcl_tm_dlv_route_probe IMPLEMENTATION.
  METHOD if_oo_adt_classrun~main.
    CONSTANTS delivery_document TYPE c LENGTH 10 VALUE '0080000050'.
    TRY.
        out->write( |Runtime user: { cl_abap_context_info=>get_user_technical_name( ) }; client: { sy-mandt }; delivery: { delivery_document }.| ).

        SELECT FROM i_outbounddeliverytp
          FIELDS *
          WHERE OutboundDelivery = @delivery_document
          INTO TABLE @DATA(deliveries).
        out->write( data = deliveries name = 'ERP_DELIVERY_HEADER' ).
        IF deliveries IS INITIAL.
          out->write( 'The ERP delivery is not visible for this user and client; no posting route can be inferred.' ).
          RETURN.
        ENDIF.

        SELECT FROM i_outbounddeliveryitemtp
          FIELDS *
          WHERE OutboundDelivery = @delivery_document
          INTO TABLE @DATA(delivery_items).
        out->write( data = delivery_items name = 'ERP_DELIVERY_ITEMS' ).

        SELECT FROM i_ewm_outbdelivorderheadertp
          FIELDS *
          WHERE OutboundDelivery = @delivery_document
          INTO TABLE @DATA(warehouse_orders).
        out->write( data = warehouse_orders name = 'WAREHOUSE_ORDERS_FOR_DELIVERY' ).

        SELECT FROM i_ewm_outbdelivorderitemtp
          FIELDS *
          WHERE OutboundDelivery = @delivery_document
          INTO TABLE @DATA(warehouse_items).
        out->write( data = warehouse_items name = 'WAREHOUSE_ITEMS_FOR_DELIVERY' ).

        IF warehouse_orders IS INITIAL AND warehouse_items IS INITIAL.
          out->write( 'No visible warehouse records matched the delivery. Verify warehouse management indicators and read authorization before classifying the delivery as inventory-managed.' ).
        ENDIF.
        out->write( 'Read-only delivery inspection completed. No event or goods issue operation was called.' ).
      CATCH cx_root INTO DATA(error).
        out->write( |Read-only delivery inspection failed: { error->get_text( ) }| ).
    ENDTRY.
  ENDMETHOD.
ENDCLASS.

