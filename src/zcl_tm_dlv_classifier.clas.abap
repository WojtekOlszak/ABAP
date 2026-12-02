CLASS zcl_tm_dlv_classifier DEFINITION PUBLIC FINAL CREATE PUBLIC.
  PUBLIC SECTION.
    INTERFACES if_oo_adt_classrun.
    TYPES ty_route TYPE c LENGTH 1.
    CONSTANTS co_route_im TYPE ty_route VALUE 'I'.
    CONSTANTS co_route_warehouse TYPE ty_route VALUE 'W'.
    CONSTANTS co_route_no_gi TYPE ty_route VALUE 'N'.
    CONSTANTS co_route_unknown TYPE ty_route VALUE 'U'.

    TYPES BEGIN OF ty_mapping.
    TYPES plant TYPE string.
    TYPES storage_location TYPE string.
    TYPES erp_logical_system TYPE string.
    TYPES warehouse TYPE string.
    TYPES availability_group TYPE string.
    TYPES END OF ty_mapping.
    TYPES tt_mappings TYPE STANDARD TABLE OF ty_mapping WITH EMPTY KEY.
    TYPES BEGIN OF ty_warehouse_order.
    TYPES warehouse_uuid TYPE x LENGTH 16.
    TYPES warehouse_order TYPE c LENGTH 35.
    TYPES warehouse TYPE c LENGTH 4.
    TYPES END OF ty_warehouse_order.
    TYPES tt_warehouse_orders TYPE STANDARD TABLE OF ty_warehouse_order WITH EMPTY KEY.
    TYPES BEGIN OF ty_result.
    TYPES outbound_delivery TYPE string.
    TYPES route TYPE ty_route.
    TYPES verified_im_delivery TYPE abap_bool.
    TYPES gi_status TYPE c LENGTH 1.
    TYPES picking_status TYPE c LENGTH 1.
    TYPES gi_completed TYPE abap_bool.
    TYPES relevant_item_count TYPE i.
    TYPES warehouse_indicated TYPE abap_bool.
    TYPES mappings TYPE tt_mappings.
    TYPES warehouse_orders TYPE tt_warehouse_orders.
    TYPES detail TYPE string.
    TYPES messages TYPE string_table.
    TYPES END OF ty_result.

    CLASS-METHODS classify_delivery
      IMPORTING iv_delivery_id TYPE string
      RETURNING VALUE(rs_result) TYPE ty_result
      RAISING zcx_tm_fo_local_evt.
  PRIVATE SECTION.
    TYPES BEGIN OF ty_storage_pair.
    TYPES plant TYPE c LENGTH 4.
    TYPES storage_location TYPE c LENGTH 4.
    TYPES END OF ty_storage_pair.
    TYPES tt_storage_pairs TYPE SORTED TABLE OF ty_storage_pair
      WITH UNIQUE KEY plant storage_location.
ENDCLASS.

CLASS zcl_tm_dlv_classifier IMPLEMENTATION.
  METHOD classify_delivery.
    rs_result-outbound_delivery = zcl_tm_im_pgi_http=>normalize_delivery_id( iv_delivery_id ).
    rs_result-route = co_route_unknown.
    DATA lookup_id TYPE c LENGTH 10.
    lookup_id = rs_result-outbound_delivery.
    TRY.
        SELECT SINGLE FROM i_outbounddeliverytp
          FIELDS OverallGoodsMovementStatus, OverallPickStatus,
                 Warehouse, DistrStatusByDecentralizedWrhs
          WHERE OutboundDelivery = @lookup_id
          INTO @DATA(header).
        IF sy-subrc <> 0.
          RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
            iv_detail = |Delivery { lookup_id } is not visible; the posting route cannot be determined.| ).
        ENDIF.
        rs_result-gi_status = header-OverallGoodsMovementStatus.
        rs_result-picking_status = header-OverallPickStatus.
        rs_result-gi_completed = xsdbool( rs_result-gi_status = 'C' ).
        APPEND |Delivery { lookup_id }: GI status { rs_result-gi_status }, picking status { rs_result-picking_status }.|
          TO rs_result-messages.

        READ ENTITIES OF i_outbounddeliverytp
          ENTITY OutboundDelivery BY \_Item
          FIELDS ( OutboundDeliveryItem Plant StorageLocation Warehouse
                   IsNotGoodsMovementsRelevant )
          WITH VALUE #( ( OutboundDelivery = lookup_id ) )
          RESULT DATA(items)
          FAILED DATA(item_failed)
          REPORTED DATA(item_reported).
        IF item_failed IS NOT INITIAL OR items IS INITIAL.
          DATA read_detail TYPE string.
          read_detail = |Delivery { lookup_id }: reading the item association failed or returned no items; the posting route cannot be determined.|.
          LOOP AT item_reported-OutboundDelivery INTO DATA(header_message).
            IF header_message-%msg IS BOUND.
              read_detail = |{ read_detail } { header_message-%msg->if_message~get_text( ) }|.
            ENDIF.
          ENDLOOP.
          LOOP AT item_reported-OutboundDeliveryItem INTO DATA(item_message).
            IF item_message-%msg IS BOUND.
              read_detail = |{ read_detail } { item_message-%msg->if_message~get_text( ) }|.
            ENDIF.
          ENDLOOP.
          RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
            iv_detail = read_detail ).
        ENDIF.
        DELETE items WHERE IsNotGoodsMovementsRelevant = abap_true.
        rs_result-relevant_item_count = lines( items ).
        IF items IS INITIAL.
          rs_result-route = co_route_no_gi.
          rs_result-detail = |Delivery { lookup_id } has no goods-movement-relevant items; no goods issue request is required.|.
          APPEND rs_result-detail TO rs_result-messages.
          RETURN.
        ENDIF.

        rs_result-warehouse_indicated = xsdbool( header-Warehouse IS NOT INITIAL
          OR header-DistrStatusByDecentralizedWrhs IS NOT INITIAL ).
        IF rs_result-warehouse_indicated = abap_true.
          APPEND |Delivery { lookup_id }: ERP warehouse or distribution status indicates warehouse processing.|
            TO rs_result-messages.
        ENDIF.

        DATA storage_pairs TYPE tt_storage_pairs.
        DATA storage_data_missing TYPE abap_bool.
        LOOP AT items INTO DATA(item).
          IF item-Warehouse IS NOT INITIAL.
            rs_result-warehouse_indicated = abap_true.
            APPEND |Delivery { lookup_id }, item { item-OutboundDeliveryItem }: ERP warehouse { item-Warehouse }.|
              TO rs_result-messages.
          ENDIF.
          IF item-Plant IS INITIAL OR item-StorageLocation IS INITIAL.
            storage_data_missing = abap_true.
            APPEND |Delivery { lookup_id }, item { item-OutboundDeliveryItem }: plant or storage location is missing.|
              TO rs_result-messages.
            CONTINUE.
          ENDIF.
          INSERT VALUE #( plant = item-Plant storage_location = item-StorageLocation )
            INTO TABLE storage_pairs.
        ENDLOOP.

        LOOP AT storage_pairs INTO DATA(storage_pair).
          SELECT SINGLE Plant FROM i_storagelocation
            WHERE Plant = @storage_pair-plant
              AND StorageLocation = @storage_pair-storage_location
            INTO @DATA(visible_plant).
          IF sy-subrc <> 0.
            storage_data_missing = abap_true.
            APPEND |Plant { storage_pair-plant }, storage location { storage_pair-storage_location }: storage location is not visible.|
              TO rs_result-messages.
          ENDIF.
          SELECT FROM i_ewm_plantstorlocmaptowhse
            FIELDS Plant AS plant, StorageLocation AS storage_location,
                   ERPLogicalSystem AS erp_logical_system,
                   EWMWarehouse AS warehouse, EWMAvailabilityGroup AS availability_group
            WHERE Plant = @storage_pair-plant
              AND StorageLocation = @storage_pair-storage_location
            INTO TABLE @DATA(mappings).
          IF mappings IS INITIAL.
            APPEND |Plant { storage_pair-plant }, storage location { storage_pair-storage_location }: no warehouse mapping found.|
              TO rs_result-messages.
          ELSE.
            rs_result-warehouse_indicated = abap_true.
            LOOP AT mappings INTO DATA(mapping).
              APPEND CORRESPONDING #( mapping ) TO rs_result-mappings.
              APPEND |Plant { mapping-plant }, storage location { mapping-storage_location }: warehouse { mapping-warehouse }, ERP logical system { mapping-erp_logical_system }.|
                TO rs_result-messages.
            ENDLOOP.
          ENDIF.
        ENDLOOP.

        SELECT FROM i_ewm_outbdelivorderheadertp
          FIELDS OutboundDeliveryOrderUUID AS warehouse_uuid,
                 EWMOutboundDeliveryOrder AS warehouse_order, EWMWarehouse AS warehouse
          WHERE OutboundDelivery = @lookup_id
          INTO TABLE @DATA(warehouse_headers).
        SELECT FROM i_ewm_outbdelivorderitemtp
          FIELDS OutboundDeliveryOrderUUID AS warehouse_uuid,
                 EWMOutboundDeliveryOrder AS warehouse_order, EWMWarehouse AS warehouse
          WHERE OutboundDelivery = @lookup_id
          INTO TABLE @DATA(warehouse_items).
        rs_result-warehouse_orders = CORRESPONDING #( warehouse_headers ).
        LOOP AT warehouse_items INTO DATA(warehouse_item).
          APPEND CORRESPONDING #( warehouse_item ) TO rs_result-warehouse_orders.
        ENDLOOP.
        SORT rs_result-warehouse_orders BY warehouse_uuid warehouse_order warehouse.
        DELETE ADJACENT DUPLICATES FROM rs_result-warehouse_orders
          COMPARING warehouse_uuid warehouse_order warehouse.
        IF rs_result-warehouse_orders IS NOT INITIAL.
          rs_result-warehouse_indicated = abap_true.
          APPEND |Delivery { lookup_id }: { lines( rs_result-warehouse_orders ) } warehouse order candidates found.|
            TO rs_result-messages.
        ENDIF.

        IF storage_data_missing = abap_true.
          rs_result-detail = |Delivery { lookup_id }: storage location data is incomplete; no posting route is confirmed.|.
        ELSEIF rs_result-warehouse_indicated = abap_true.
          rs_result-route = co_route_warehouse.
          rs_result-detail = |Delivery { lookup_id }: warehouse processing is indicated; resolve and verify the warehouse order before posting.|.
        ELSE.
          rs_result-route = co_route_im.
          rs_result-verified_im_delivery = abap_true.
          rs_result-detail = |Delivery { lookup_id }: inventory management route verified for all goods-movement-relevant items.|.
        ENDIF.
        APPEND rs_result-detail TO rs_result-messages.
        IF rs_result-gi_completed = abap_true.
          APPEND |Delivery { lookup_id }: ERP goods issue is already complete; do not issue another ERP posting request.|
            TO rs_result-messages.
        ENDIF.
      CATCH zcx_tm_fo_local_evt INTO DATA(classification_error).
        RAISE EXCEPTION classification_error.
      CATCH cx_root INTO DATA(error).
        RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
          iv_detail = |Delivery classification failed for { lookup_id }: { error->get_text( ) }|
          previous = error ).
    ENDTRY.
  ENDMETHOD.

  METHOD if_oo_adt_classrun~main.
    out->write( |Runtime user: { cl_abap_context_info=>get_user_technical_name( ) }; client: { sy-mandt }.| ).
    TRY.
        DATA(result) = classify_delivery( '0080000050' ).
        out->write( data = result name = 'DELIVERY_CLASSIFICATION' ).
        IF result-route = co_route_unknown.
          out->write( 'INCOMPLETE: DELIVERY_CLASSIFICATION. Posting remains blocked.' ).
        ELSE.
          out->write( 'PASS: DELIVERY_CLASSIFICATION. Read-only classification completed.' ).
        ENDIF.
      CATCH cx_root INTO DATA(error).
        out->write( |FAIL: DELIVERY_CLASSIFICATION. { error->get_text( ) }| ).
    ENDTRY.
    out->write( 'No goods issue, event, or processing record was created.' ).
  ENDMETHOD.
ENDCLASS.

